import AppKit
import BrattyAgents
import BrattyInspect
import BrattyTerminal
import BrattyWorkspace
import SwiftUI

/// The sidebar's Steps, Session info and Terminals pages.
/// Call `InspectorPages.register()` once before the panel is first shown.
@MainActor public enum InspectorPages {
    public static func register() {
        SidePanelPages.make[.steps] = { InspectorPage(controller: $0, kind: .steps) }
        SidePanelPages.make[.session] = { InspectorPage(controller: $0, kind: .session) }
        SidePanelPages.make[.terminals] = { InspectorPage(controller: $0, kind: .terminals) }
    }
}

@MainActor final class InspectorPage: SidePanelPage {
    weak var controller: BrattyController?
    private let kind: SidePanelKind
    let inspector = InspectorModel()
    let terminals = TerminalsModel()
    let view: NSView
    var context: SidePanelContext?
    private var timer: Timer?
    private var reading = false
    private var source: (path: String, reader: SessionInspector)?
    /// What the Terminals page keeps between ticks (SessionInfoViewTerminals.swift).
    var running = TerminalsCache()

    init(controller: BrattyController, kind: SidePanelKind) {
        self.controller = controller
        self.kind = kind
        switch kind {
        case .steps: view = NSHostingView(rootView: SessionStepsView(model: inspector))
        case .terminals: view = NSHostingView(rootView: TerminalsView(model: terminals))
        default: view = NSHostingView(rootView: SessionInfoView(model: inspector))
        }
        inspector.reload = { [weak self] in self?.refresh() }
        inspector.jump = { [weak self] turn in self?.jump(turn) }
        terminals.perform = { [weak self] action, node, name in self?.perform(action, node, name) }
    }

    func follow(_ context: SidePanelContext) {
        if context.paneID != self.context?.paneID || context.transcriptPath != self.context?.transcriptPath {
            inspector.conversation = ""
            inspector.steps = []
            inspector.info = SessionInfo()
            inspector.state = context.transcriptPath == nil ? .noSession : .loading
        }
        self.context = context
        if timer != nil { refresh() }
    }

    func setShown(_ shown: Bool) {
        timer?.invalidate()
        timer = nil
        guard shown else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    func refresh() {
        if kind == .terminals { return refreshTerminals() }
        guard let path = context?.transcriptPath else {
            inspector.state = .noSession
            return
        }
        guard !reading else { return }
        reading = true
        let agent = InspectAgent(rawValue: context?.agentKind.rawValue ?? "") ?? .claude
        if source?.path != path { source = (path, SessionInspector(file: URL(fileURLWithPath: path), agent: agent)) }
        guard let reader = source?.reader else { return }
        Task { [weak self] in
            if let self {
                await InspectorAdapter.read(reader, into: self.inspector, process: self.agentProcess()) {
                    self.context?.transcriptPath == path
                }
                self.reading = false
            }
        }
    }

    private var pane: Pane? {
        controller?.model.workspaces.flatMap(\.panes).first { $0.id == context?.paneID }
    }

    /// The agent in the followed pane, while it runs in the foreground.
    private func agentProcess() -> SessionInfo.Process? {
        guard let pane, let row = ProcessTree.process(pane.surface.foregroundPID),
              !InspectorAdapter.isShell(row) else { return nil }
        let now = Date()
        var cpu = row.cpu
        if let old = running.agent, old.pid == row.pid, now > old.at {
            cpu = max(0, row.cpuTime - old.cpuTime) / now.timeIntervalSince(old.at) * 100
        }
        running.agent = (row.pid, row.cpuTime, now)
        return .init(pid: Int(row.pid), name: row.name, uptime: now.timeIntervalSince(row.started), cpu: cpu,
                     memory: Int(row.memory))
    }

    /// Scroll the pane to the prompt of `turn`.
    private func jump(_ turn: Int) {
        guard let pane, let reader = source?.reader else { return }
        let conversation = inspector.conversation.isEmpty ? "main" : inspector.conversation
        Task { [weak self, weak pane] in
            let runs = await reader.trace(conversation: conversation).runs
            guard let self, let pane else { return }
            guard let row = InspectorAdapter.row(of: turn, prompts: runs.map(\.title), screen: pane.surface.screenLines())
            else { return NSSound.beep() }
            self.controller?.focus(pane)
            _ = pane.surface.performBindingAction("scroll_to_row:\(max(0, row - 2))")
        }
    }
}

/// From the session reader to what the pages draw.
@MainActor public enum InspectorAdapter {
    /// The screen row where the prompt of `turn` starts; nil when it is no longer in the scrollback.
    public nonisolated static func row(of turn: Int, prompts: [String], screen: [String]) -> Int? {
        let turns = prompts.enumerated().map { TurnLocator.PromptTurn(index: $0.offset, prompt: $0.element, hasReply: true) }
        return TurnLocator.locate(rows: screen, turns: turns).promptHeads().first { $0.turn == turn }?.row
    }

    nonisolated static func isShell(_ row: ProcessInfoRow) -> Bool {
        ["zsh", "bash", "fish", "sh", "login", "nu"].contains(row.name.drop { $0 == "-" }.lowercased())
    }

    public static func read(file: URL, agent: InspectAgent, into model: InspectorModel) async {
        await read(SessionInspector(file: file, agent: agent), into: model) { true }
    }

    /// One reading of the conversation the model shows. `current`: the model still follows this session.
    static func read(_ reader: SessionInspector, into model: InspectorModel, process: SessionInfo.Process? = nil,
                     current: () -> Bool) async {
        let summary = await reader.refresh()
        let picked = model.conversation.isEmpty ? "main" : model.conversation
        let trace = await reader.trace(conversation: picked)
        let steps = await reader.steps(conversation: picked)
        let prompt = await reader.prompt(conversation: picked)
        let used = await reader.context(conversation: picked)
        let entries = await reader.entries(conversation: picked)
        guard current(), picked == (model.conversation.isEmpty ? "main" : model.conversation) else { return }

        let old = Dictionary(model.steps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        model.steps = steps.map { s in
            let kind: StepItem.Kind = switch s.kind {
            case .thought: .thought
            case .command: .command
            case .read, .edit, .write: .file
            case .search: .search
            case .subagent: .subagent
            case .ask: .prompt
            case .tool: .other
            }
            let id = "\(picked)/\(s.id)"
            // A finished step keeps what was read for it; a running one is read again.
            let kept = s.running ? nil : old[id]
            return StepItem(id: id, kind: kind, title: s.title, detail: s.detail, duration: s.duration,
                            input: kept?.input ?? "", output: kept?.output ?? "", failed: s.isError, turn: s.turn)
        }
        model.stepContent = { id in
            guard let n = Int(id.split(separator: "/").last ?? ""),
                  let c = await reader.stepContent(n, conversation: picked) else { return ("", "") }
            return (c.input, c.output ?? "")
        }
        model.entryJSON = { id in
            guard let n = Int(id) else { return "" }
            return await reader.entryJSON(n, conversation: picked) ?? "This entry can no longer be read."
        }

        var info = SessionInfo()
        let o = summary.overview
        info.agent = o.agent.rawValue
        info.sessionID = o.sessionID ?? ""
        info.model = [o.model, o.effort].compactMap { $0 }.joined(separator: ", ")
        info.provider = o.provider ?? ""
        info.location = o.location ?? ""
        info.branch = o.branch ?? ""
        info.version = o.version ?? ""
        info.started = o.started
        info.conversations = summary.conversations.map {
            .init(id: $0.id, name: $0.name, model: $0.model ?? "", state: $0.state.rawValue, lastActivity: $0.lastActivity)
        }
        info.folder = o.files.first?.url.deletingLastPathComponent().path ?? ""
        info.files = o.files.map { .init(name: $0.url.lastPathComponent, bytes: $0.bytes) }
        info.usage = o.usage.map {
            .init(model: $0.model, input: $0.tokens.input, output: $0.tokens.output, cacheRead: $0.tokens.cacheRead,
                  cacheWrite: $0.tokens.cacheWrite, cost: $0.cost?.usd)
        }
        info.processes = process.map { [$0] } ?? []
        info.errors = trace.totals.errors
        info.requests = trace.requests.map { .init(input: $0.input, cached: $0.cached) }
        info.runs = trace.runs.map { run in
            let spans = run.spans.map { s in
                SessionInfo.Span(id: "\(run.id)/\(s.id)", name: s.name,
                                 start: max(0, s.start.flatMap { a in run.start.map { a.timeIntervalSince($0) } } ?? 0),
                                 duration: s.duration ?? 0, isModel: s.kind == .model, depth: s.depth)
            }
            let facts = [run.start?.formatted(date: .omitted, time: .standard) ?? "",
                         InspectorFormat.duration(run.duration), run.cost.map { String(format: "$%.4f", $0.usd) } ?? ""]
            return .init(id: "\(run.id)", prompt: run.title, summary: facts.filter { !$0.isEmpty }.joined(separator: "  "),
                         spans: spans)
        }
        info.systemSections = prompt.sections.map { .init(name: $0.name, tokens: $0.estimatedTokens, text: $0.text) }
        info.tools = prompt.tools.map { .init(name: $0.name, tokens: $0.estimatedTokens, text: $0.text) }
        info.messages = used.messages.map {
            let role = switch $0.role {
            case .system: "System"
            case .user: "User"
            case .assistant: "Assistant"
            case .toolResult: "Tool results"
            }
            return .init(role: role, tool: $0.tool ?? "", tokens: $0.estimatedTokens)
        }
        if let point = used.lastRequest, let t = used.lastTokens {
            info.lastRequest = .init(started: point.time, model: point.model, input: t.totalInput,
                                     cacheRead: t.cacheRead, cacheWrite: t.cacheWrite, output: t.output)
        }
        info.shells = summary.tasks.live.filter { $0.kind == .shell }.map { .init(id: $0.id, title: $0.title, state: "running") }
        info.subagents = summary.conversations.filter { $0.parent != nil }.map {
            .init(id: $0.id, title: $0.name, state: $0.state.rawValue, detail: $0.model ?? "")
        }
        info.liveTasks = summary.tasks.live.map { .init(id: $0.id, title: $0.title, state: "running") }
        info.todos = summary.tasks.todos.map { .init(id: $0.id, title: $0.text, state: $0.status) }
        info.entries = entries.map {
            .init(id: "\($0.id)", title: "#\($0.id) \($0.type)", kind: $0.role ?? "", json: "")
        }
        info.documents = documents(info, picked: picked)
        model.info = info
        model.state = .ready
    }

    /// What is known about the session besides its entries, one JSON document each; empty ones left out.
    static func documents(_ info: SessionInfo, picked: String) -> [SessionInfo.Record] {
        func record(_ title: String, _ object: Any) -> SessionInfo.Record {
            let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            return .init(id: "doc/\(title)", title: title, json: AgentSecrets.mask(String(decoding: data ?? Data(), as: UTF8.self)))
        }
        func filled(_ d: [String: String]) -> [String: String] { d.filter { !$0.value.isEmpty } }
        var out = [record("\(info.agent).agent", filled([
            "model": info.model, "provider": info.provider, "version": info.version,
            "folder": info.location, "branch": info.branch]))]
        if !info.usage.isEmpty {
            out.append(record("\(info.agent).usage", info.usage.map {
                ["model": $0.model, "input": $0.input, "output": $0.output, "cacheRead": $0.cacheRead,
                 "cacheWrite": $0.cacheWrite, "cost": $0.cost ?? NSNull()] as [String: Any]
            }))
        }
        if !info.todos.isEmpty { out.append(record("\(info.agent).todos", info.todos.map { ["text": $0.title, "status": $0.state] })) }
        if let c = info.conversations.first(where: { $0.id == picked }) {
            out.append(record("Conversation record", filled([
                "id": c.id, "name": c.name, "model": c.model, "state": c.state,
                "lastActivity": c.lastActivity.map { ISO8601DateFormatter().string(from: $0) } ?? "",
                "sessionID": info.sessionID])))
        }
        return out
    }
}
