import BrattyAgents
import Foundation

/// One session file: reads what was appended and keeps small records. Full text stays on disk
/// and is read again by line offset.
struct InspectLog {
    struct Line { var offset: Int; var length: Int; var type: String; var role: String? }

    struct Step {
        var value: InspectStep
        var masked = false
        var callID = ""
        var line: Int
        var resultLine: Int?
    }

    struct Call {
        var key: String?
        var model = ""
        var tokens = InspectTokens()
        var recorded: Double?
        var span: Int
        var run: Int
        var time: Date?
        var cost: InspectCost? {
            recorded.map { InspectCost(usd: $0, source: .recorded) } ?? InspectPrices.cost(model: model, tokens: tokens)
        }
    }

    struct Run { var title: String; var start: Date?; var end: Date?; var spans: [Int] = [] }

    /// A line longer than this is listed but not parsed.
    static let maxLine = 16 << 20

    let url: URL
    let agent: InspectAgent
    var facts = InspectFacts()
    var lines: [Line] = []
    var steps: [Step] = []
    var spans: [InspectSpan] = []
    var runs: [Run] = []
    var calls: [Call] = []
    private var callIndex: [String: Int] = [:]
    /// The model call that usage without an id belongs to.
    private var openCall: Int?
    /// Tool call id -> (span, step), until its result comes.
    private(set) var pending: [String: (span: Int, step: Int)] = [:]
    private(set) var messages: [InspectMessage] = []
    private(set) var parts: [String: InspectPromptPart] = [:]
    private(set) var partOrder: [String] = []
    private var maskedParts: Set<String> = []
    private(set) var todos: [InspectTodo] = []
    private(set) var shells: [String: InspectLive] = [:]
    private var shellCalls: [String: String] = [:]
    private var taskCalls: [String: String] = [:]
    private(set) var started: Date?
    private(set) var lastActivity: Date?
    /// When the last prompt or result was written: the next model call started then.
    private var boundary: Date?
    private(set) var turnEnded = false
    private(set) var size = 0
    private var readBytes = 0
    private var inode = 0
    private var tail = Data()
    private var skipping = false

    init(url: URL, agent: InspectAgent) { (self.url, self.agent) = (url, agent) }

    // MARK: reading

    mutating func update() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        let newSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
        let ino = (attrs[.systemFileNumber] as? NSNumber)?.intValue ?? 0
        var appended = ino == inode && newSize >= readBytes
        if appended, !tail.isEmpty {
            try? h.seek(toOffset: UInt64(readBytes - tail.count))
            appended = (try? h.read(upToCount: tail.count)) == tail
        }
        if !appended { self = InspectLog(url: url, agent: agent) }
        inode = ino
        size = newSize
        try? h.seek(toOffset: UInt64(readBytes))
        var buffer = Data()
        var offset = readBytes // file offset of buffer's first byte
        while offset + buffer.count < newSize {
            let more = autoreleasepool { try? h.read(upToCount: min(4 << 20, newSize - offset - buffer.count)) }
            guard let more, !more.isEmpty else { break }
            buffer.append(more)
            var from = buffer.startIndex
            while let nl = buffer[from...].firstIndex(of: 10) {
                let length = nl - from
                if skipping {
                    skipping = false
                    lines[lines.count - 1].length += length
                } else if length > 0 {
                    let data = buffer.subdata(in: from..<nl)
                    autoreleasepool { take(data, offset: offset + (from - buffer.startIndex)) }
                }
                from = nl + 1
            }
            offset += from - buffer.startIndex
            buffer = buffer.subdata(in: from..<buffer.endIndex)
            if skipping || buffer.count > Self.maxLine {
                if !skipping { lines.append(Line(offset: offset, length: 0, type: "oversized", role: nil)) }
                skipping = true
                lines[lines.count - 1].length += buffer.count
                offset += buffer.count
                buffer = Data()
            }
        }
        // A half-written line stays unread until its newline arrives.
        readBytes = offset
        let n = min(64, readBytes)
        try? h.seek(toOffset: UInt64(readBytes - n))
        tail = (try? h.read(upToCount: n)) ?? Data()
    }

    private mutating func take(_ data: Data, offset: Int) {
        let number = lines.count
        guard let l = InspectDecode.line(data, agent: agent, facts: &facts) else {
            lines.append(Line(offset: offset, length: data.count, type: "malformed", role: nil))
            return
        }
        lines.append(Line(offset: offset, length: data.count, type: l.type, role: l.role))
        if let t = l.time {
            started = started ?? t
            lastActivity = max(lastActivity ?? t, t)
        }
        for event in l.events { apply(event, at: l.time, line: number) }
    }

    /// The decoded events of one line, read again from disk.
    func events(line number: Int) -> [InspectEvent] {
        guard let data = data(line: number) else { return [] }
        var f = facts
        return InspectDecode.line(data, agent: agent, facts: &f)?.events ?? []
    }

    func data(line number: Int) -> Data? {
        guard lines.indices.contains(number), lines[number].length <= Self.maxLine,
              let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        try? h.seek(toOffset: UInt64(lines[number].offset))
        return try? h.read(upToCount: lines[number].length)
    }

    // MARK: building

    static func oneLine(_ s: String, _ limit: Int = 300) -> String {
        // Masked before the cut: a secret cut in half is no longer recognized.
        let s = s.utf8.count > limit ? mask(String(s.prefix(4096))) : s
        return String(s.prefix(limit * 2).split(whereSeparator: \.isNewline).joined(separator: " ").prefix(limit))
    }

    private static func estimate(_ chars: Int) -> Int { (chars + 3) / 4 }

    private mutating func message(_ role: InspectMessage.Role, _ tool: String?, _ chars: Int) {
        messages.append(InspectMessage(id: messages.count + 1, role: role, tool: tool, estimatedTokens: Self.estimate(chars)))
    }

    private mutating func run() -> Int {
        if runs.isEmpty { runs.append(Run(title: "", start: lastActivity)) }
        return runs.count - 1
    }

    private mutating func span(_ s: InspectSpan) -> Int {
        var s = s
        s.id = spans.count
        let r = run()
        spans.append(s)
        runs[r].spans.append(s.id)
        return s.id
    }

    /// The model call with this id (or the open one), made when there is none.
    private mutating func call(_ key: String?, at time: Date?) -> Int {
        if let key, let i = callIndex[key] { return i }
        if key == nil, let i = openCall { return i }
        let start = boundary ?? time
        let s = span(InspectSpan(id: 0, kind: .model, name: facts.model ?? "model", start: start, duration: nil,
                                 depth: 0, isError: false))
        calls.append(Call(key: key, model: facts.model ?? "", span: s, run: run(), time: start))
        if let key { callIndex[key] = calls.count - 1 }
        openCall = calls.count - 1
        return calls.count - 1
    }

    private mutating func end(_ i: Int, at time: Date?) {
        let s = calls[i].span
        if let time, let start = spans[s].start { spans[s].duration = max(spans[s].duration ?? 0, time.timeIntervalSince(start)) }
    }

    private mutating func addStep(_ kind: InspectStep.Kind, _ title: String, _ detail: String, at time: Date?, line: Int,
                                  callID: String = "") -> Int {
        steps.append(Step(value: InspectStep(id: steps.count, kind: kind, title: title, detail: Self.oneLine(detail),
                                             start: time, duration: nil, isError: false, running: false,
                                             turn: runs.isEmpty ? nil : runs.count - 1),
                          callID: callID, line: line))
        return steps.count - 1
    }

    private mutating func apply(_ event: InspectEvent, at time: Date?, line: Int) {
        if let time, !runs.isEmpty {
            switch event {
            case .prompt, .part: break
            default: runs[runs.count - 1].end = time
            }
        }
        switch event {
        case .prompt(let text):
            // Codex writes a prompt twice in some versions.
            if let last = runs.last, last.spans.isEmpty, last.title == Self.oneLine(text, 120) { return }
            runs.append(Run(title: Self.oneLine(text, 120), start: time))
            message(.user, nil, text.utf8.count)
            boundary = time
            openCall = nil
            turnEnded = false
        case .part(let kind, let id, let text):
            let key = "\(kind.rawValue) \(id)"
            if parts[key] == nil { partOrder.append(key) }
            // ponytail: 64 KB a part is kept; longer text is cut.
            maskedParts.remove(key)
            parts[key] = InspectPromptPart(id: key, kind: kind, name: id, text: String(text.prefix(64 << 10)),
                                           estimatedTokens: Self.estimate(text.utf8.count))
        case .text(let key, let text):
            end(call(key, at: time), at: time)
            message(.assistant, nil, text.utf8.count)
        case .thought(let key, let text):
            end(call(key, at: time), at: time)
            if !text.isEmpty {
                _ = addStep(.thought, "Thought", text, at: time, line: line)
                message(.assistant, nil, text.utf8.count)
            }
        case .toolCall(let key, let id, let name, let input):
            end(call(key, at: time), at: time)
            let (kind, title, detail) = Self.describe(name, input)
            let step = addStep(kind, title, detail, at: time, line: line, callID: id)
            steps[step].value.running = true
            let s = span(InspectSpan(id: 0, kind: .tool, name: name, start: time, duration: nil, depth: 0,
                                     isError: false, stepID: step))
            pending[id] = (s, step)
            message(.assistant, name, InspectDecode.json(input).utf8.count)
            note(name, id: id, input: input as? [String: Any] ?? [:], at: time, detail: detail)
            turnEnded = false
        case .toolResult(let id, let output, let isError, let seconds, let nested):
            boundary = time
            // Codex writes the call's usage after its tool results, so only usage closes it there.
            if agent != .codex { openCall = nil }
            guard let p = pending.removeValue(forKey: id) else { return message(.toolResult, nil, output.utf8.count) }
            let duration = seconds ?? time.flatMap { t in spans[p.span].start.map { t.timeIntervalSince($0) } }
            spans[p.span].duration = duration
            spans[p.span].isError = isError
            steps[p.step].value.duration = duration
            steps[p.step].value.isError = isError
            steps[p.step].value.running = false
            steps[p.step].resultLine = line
            message(.toolResult, spans[p.span].name, output.utf8.count)
            for (name, inner) in nested {
                _ = span(InspectSpan(id: 0, kind: .tool, name: name, start: spans[p.span].start, duration: inner,
                                     depth: 1, isError: false))
            }
            result(id: id, output: output, isError: isError)
        case .usage(let key, let model, let tokens, let cost, let seconds):
            let i = call(key, at: time)
            calls[i].tokens = tokens
            calls[i].recorded = cost
            if let model { calls[i].model = model; spans[calls[i].span].name = model }
            spans[calls[i].span].tokens = tokens
            spans[calls[i].span].cost = calls[i].cost
            if let seconds {
                spans[calls[i].span].duration = seconds
            } else {
                end(i, at: time)
            }
            // Codex has no message ids: its usage line closes the call.
            if key == nil { openCall = nil; boundary = time }
        case .stopped: turnEnded = true
        case .finishedTask(let id): shells[id] = nil
        case .compacted:
            messages = []
            // What was injected before is gone with the messages.
            partOrder.removeAll { parts[$0]?.kind == .context }
            parts = parts.filter { $0.value.kind != .context }
        }
    }

    static func describe(_ name: String, _ input: Any) -> (InspectStep.Kind, String, String) {
        let o = input as? [String: Any] ?? [:]
        func first(_ keys: String...) -> String? {
            for k in keys {
                if let s = o[k] as? String, !s.isEmpty { return s }
                if let a = o[k] as? [String], !a.isEmpty { return a.joined(separator: " ") }
            }
            return nil
        }
        let detail = first("command", "cmd", "file_path", "path", "pattern", "query", "url", "description", "prompt",
                           "question", "i", "code", "input") ?? (input as? String) ?? InspectDecode.json(input)
        if let todos = todoEntries(input) {
            let done = todos.count { $0.status == "completed" }
            return (.tool, "To-do list", "\(done) of \(todos.count) done")
        }
        switch name.lowercased() {
        case "bash", "shell", "exec_command", "shell_command", "local_shell": return (.command, "Ran a command", detail)
        case "read", "read_file", "notebookread", "view_image": return (.read, "Read", detail)
        case "edit", "multiedit", "notebookedit", "apply_patch": return (.edit, "Edited", detail)
        case "write", "write_file": return (.write, "Wrote", detail)
        case "grep", "glob", "search", "find", "web_search", "websearch", "toolsearch": return (.search, "Searched", detail)
        case "askuserquestion", "ask", "request_user_input": return (.ask, "Asked", detail)
        case "agent", "task", "spawn_agent": return (.subagent, "Subagent", first("description", "i", "task_name", "message") ?? detail)
        default: return (.tool, name, detail)
        }
    }

    // MARK: to-dos and background shells

    /// The list a TodoWrite (`todos`) or Codex `update_plan` (`plan`) call carries.
    private static func todoEntries(_ input: Any) -> [(text: String, status: String)]? {
        let o = input as? [String: Any]
        guard let list = (o?["todos"] ?? o?["plan"]) as? [[String: Any]], !list.isEmpty else { return nil }
        return list.map { (oneLine($0["content"] as? String ?? $0["step"] as? String ?? ""), $0["status"] as? String ?? "pending") }
    }

    /// The same list as a reader sees it, one item a line.
    static func todoLines(_ input: Any) -> String? {
        todoEntries(input)?.map { t in
            "\(t.status == "completed" ? "[x]" : t.status == "in_progress" ? "[>]" : "[ ]") \(t.text)"
        }.joined(separator: "\n")
    }

    private mutating func todoList(_ list: [[String: Any]]) {
        todos = list.enumerated().map { i, t in
            InspectTodo(id: "\(i + 1)", text: Self.oneLine(t["content"] as? String ?? t["step"] as? String ?? ""),
                        status: t["status"] as? String ?? "pending",
                        phase: (t["phase"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    private mutating func note(_ name: String, id: String, input: [String: Any], at time: Date?, detail: String) {
        switch name {
        case "TodoWrite", "todo_write": todoList(input["todos"] as? [[String: Any]] ?? [])
        case "update_plan": todoList(input["plan"] as? [[String: Any]] ?? [])
        case "TaskCreate": taskCalls[id] = Self.oneLine(input["subject"] as? String ?? "")
        case "TaskUpdate":
            let task = input["taskId"] as? String ?? (input["taskId"] as? NSNumber)?.stringValue ?? ""
            guard let i = todos.firstIndex(where: { $0.id == task }) else { return }
            if let s = input["status"] as? String { todos[i].status = s }
            if let s = input["subject"] as? String { todos[i].text = Self.oneLine(s) }
            if todos[i].status == "deleted" { todos.remove(at: i) }
        case "TaskStop", "KillShell", "KillBash":
            if let s = input["task_id"] as? String ?? input["shell_id"] as? String { shells[s] = nil }
        default:
            if input["run_in_background"] as? Bool == true, name != "Agent", name != "Task" { shellCalls[id] = Self.oneLine(detail) }
        }
    }

    private mutating func result(id: String, output: String, isError: Bool) {
        if let subject = taskCalls.removeValue(forKey: id), !isError {
            let task = output.firstMatch(of: /#(\d+)/).map { String($0.1) } ?? "\(todos.count + 1)"
            todos.removeAll { $0.id == task }
            todos.append(InspectTodo(id: task, text: subject, status: "pending"))
        }
        if let title = shellCalls.removeValue(forKey: id), let m = output.prefix(400).firstMatch(of: /ID: ([A-Za-z0-9_\-]+)/) {
            shells[String(m.1)] = InspectLive(id: String(m.1), kind: .shell, title: title, since: lastActivity)
        }
        // omp's `todo` result: {"phases":[{"tasks":[...]}]}.
        if output.hasPrefix("{"), output.contains("\"phases\""),
           let o = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [String: Any],
           let phases = o["phases"] as? [[String: Any]] {
            todoList(phases.flatMap { phase in
                (phase["tasks"] as? [[String: Any]] ?? []).map { $0.merging(["phase": phase["name"] as? String ?? ""]) { own, _ in own } }
            })
        }
    }

    // MARK: snapshots

    func state(now: Date) -> InspectState {
        if turnEnded, pending.isEmpty { return .done }
        // ponytail: a file silent for 10 minutes is idle; a longer-running tool reads as idle.
        guard let lastActivity, now.timeIntervalSince(lastActivity) < 600 else { return .idle }
        return .running
    }

    static func total(_ costs: [InspectCost?]) -> InspectCost? {
        var usd = 0.0, recorded = true
        for c in costs {
            guard let c else { return nil }
            usd += c.usd
            recorded = recorded && c.source == .recorded
        }
        return costs.isEmpty ? nil : InspectCost(usd: usd, source: recorded ? .recorded : .priceTable)
    }

    func trace() -> InspectTrace {
        var byRun: [Int: [Call]] = [:]
        for c in calls { byRun[c.run, default: []].append(c) }
        var totals = InspectTotals()
        totals.runs = runs.count
        totals.modelCalls = calls.count
        totals.toolCalls = spans.count { $0.kind == .tool }
        totals.errors = spans.count { $0.isError }
        totals.tokens = calls.reduce(InspectTokens()) { $0 + $1.tokens }
        totals.cost = Self.total(calls.map(\.cost))
        let out = runs.enumerated().map { i, r in
            let own = byRun[i] ?? []
            return InspectRun(
                id: i, title: AgentSecrets.mask(r.title), start: r.start,
                duration: r.start.flatMap { s in r.end.map { $0.timeIntervalSince(s) } },
                spans: r.spans.map { spans[$0] }, tokens: own.reduce(InspectTokens()) { $0 + $1.tokens },
                cost: Self.total(own.map(\.cost)))
        }
        return InspectTrace(totals: totals, requests: calls.map(Self.point), runs: out)
    }

    private static func point(_ c: Call) -> InspectContextPoint {
        InspectContextPoint(time: c.time, model: c.model, input: c.tokens.totalInput, cached: c.tokens.cacheRead)
    }

    mutating func maskedSteps() -> [InspectStep] {
        for i in steps.indices where !steps[i].masked {
            steps[i].value.detail = Self.mask(steps[i].value.detail)
            steps[i].masked = true
        }
        return steps.map(\.value)
    }

    func content(step id: Int) -> InspectStepContent? {
        guard steps.indices.contains(id) else { return nil }
        let s = steps[id]
        var input = "", output: String?
        for e in events(line: s.line) {
            if case .toolCall(_, let callID, _, let value) = e, callID == s.callID {
                input = Self.todoLines(value) ?? InspectDecode.json(Self.masked(value))
            }
            // ponytail: with several thoughts on one line the step's detail picks the right one.
            if s.value.kind == .thought, case .thought(_, let t) = e,
               input.isEmpty || Self.mask(Self.oneLine(t)) == Self.mask(s.value.detail) { input = t }
        }
        if let line = s.resultLine {
            for e in events(line: line) {
                if case .toolResult(let callID, let text, _, _, _) = e, callID == s.callID { output = text }
            }
        }
        return InspectStepContent(input: Self.shown(input), output: output.map(Self.shown))
    }

    /// Masked, and cut at 1 MB.
    static func shown(_ s: String) -> String {
        let cut = s.utf8.count > 1 << 20
        return mask(cut ? String(s.prefix(1 << 20)) : s) + (cut ? "\n[cut at 1 MB]" : "")
    }

    static func mask(_ text: String) -> String { AgentSecrets.mask(text) }

    /// Every string in a decoded JSON value masked: once serialized, a quoted secret's quotes are
    /// escaped and `mask` no longer sees where it ends.
    static func masked(_ v: Any) -> Any {
        switch v {
        case let s as String: mask(s)
        case let a as [Any]: a.map(masked)
        case let d as [String: Any]: d.mapValues(masked)
        default: v
        }
    }

    mutating func prompt() -> InspectPrompt {
        for key in partOrder where !maskedParts.contains(key) {
            let text = Self.mask(parts[key]?.text ?? "")
            parts[key]?.text = text
            maskedParts.insert(key)
        }
        let all = partOrder.compactMap { parts[$0] }
        // Recorded as sent only when the file holds the system prompt itself.
        let recorded = all.contains { $0.kind == .system && !$0.name.hasPrefix("developer ") }
        let note = switch agent {
        case .claude where recorded: "The system prompt is the one Claude Code saved in this transcript. Tool schemas are not recorded: tools are listed by name only where the file names them."
        case .claude: "Claude Code did not save its system prompt or tool schemas in this transcript. Shown: instruction files, skills, MCP instructions and tool names found in it. Built-in tools are not listed."
        case .codex where recorded: "Base instructions come from the rollout. Built-in tool schemas are not recorded."
        case .codex: "This rollout does not hold Codex's base instructions or built-in tool schemas."
        case .pi where recorded: "Replayed from the system messages in the session file."
        case .pi, .omp: "The session file does not hold the system prompt or tool schemas. Shown: what it does record."
        }
        return InspectPrompt(estimated: !(recorded && agent == .pi), note: note,
                             sections: all.filter { $0.kind != .tool }, tools: all.filter { $0.kind == .tool })
    }

    func context() -> InspectContext {
        func sum(_ role: InspectMessage.Role) -> Int { messages.reduce(0) { $0 + ($1.role == role ? $1.estimatedTokens : 0) } }
        var system = 0, tools = 0
        for p in parts.values {
            if p.kind == .tool { tools += p.estimatedTokens } else { system += p.estimatedTokens }
        }
        let last = calls.last { $0.tokens.totalInput > 0 }
        return InspectContext(system: system + sum(.system), tools: tools, user: sum(.user), assistant: sum(.assistant),
                              toolResults: sum(.toolResult), messages: messages, lastRequest: last.map(Self.point),
                              lastTokens: last?.tokens, window: facts.window)
    }

    func entries() -> [InspectEntry] {
        lines.enumerated().map { InspectEntry(id: $0.offset + 1, type: $0.element.type, role: $0.element.role, bytes: $0.element.length) }
    }

    func entryJSON(_ id: Int) -> String? {
        guard let data = data(line: id - 1) else { return nil }
        guard let o = try? JSONSerialization.jsonObject(with: data) else { return Self.shown(String(decoding: data, as: UTF8.self)) }
        return Self.shown(InspectDecode.json(Self.masked(o)))
    }
}
