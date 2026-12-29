import BrattyAgents
import Foundation

/// The data behind the session sidebar. An actor, so all reading happens off the main thread.
/// Creating one reads nothing; `refresh()` reads what was appended since the last call.
public actor SessionInspector {
    public nonisolated let file: URL
    public nonisolated let agent: InspectAgent
    private var main: InspectLog
    private var subs: [String: InspectLog] = [:]
    /// Codex rollouts already looked at: file name -> whether it is a child of this session.
    private var codexSeen: [String: Bool] = [:]

    public init(file: URL, agent: InspectAgent) {
        (self.file, self.agent) = (file, agent)
        main = InspectLog(url: file, agent: agent)
    }

    @discardableResult
    public func refresh() -> InspectSummary {
        main.update()
        for url in subagentFiles() {
            let id = url.deletingPathExtension().lastPathComponent
            var log = subs[id] ?? InspectLog(url: url, agent: agent)
            subs[id] = nil // so the update mutates in place
            log.update()
            subs[id] = log
        }
        return summary()
    }

    private func subagentFiles() -> [URL] {
        let fm = FileManager.default
        if agent == .codex { return codexChildren() }
        var dir = file.deletingPathExtension()
        if agent == .claude { dir.append(path: "subagents") }
        guard let walk = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return walk.compactMap { $0 as? URL }
            .filter { $0.pathExtension == "jsonl" && $0.lastPathComponent != "journal.jsonl" }
            .sorted { $0.path < $1.path }
    }

    // ponytail: only rollouts in the parent's day folder are searched; a child begun after
    // midnight is missed.
    private func codexChildren() -> [URL] {
        guard let session = main.facts.sessionID else { return [] }
        let dir = file.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.sorted().compactMap { name in
            guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl"), name != file.lastPathComponent else { return nil }
            let url = dir.appending(path: name)
            if codexSeen[name] == nil, let h = try? FileHandle(forReadingFrom: url) {
                defer { try? h.close() }
                // The first line (session_meta) holds the base instructions, so it can be long.
                let head = (try? h.read(upToCount: 512 << 10)) ?? Data()
                if let nl = head.firstIndex(of: 10) {
                    var facts = InspectFacts()
                    _ = InspectDecode.line(head[..<nl], agent: .codex, facts: &facts)
                    codexSeen[name] = facts.parentThread == session
                }
            }
            return codexSeen[name] == true ? url : nil
        }
    }

    private func log(_ id: String) -> InspectLog? { id == "main" ? main : subs[id] }

    /// Claude writes `<name>.meta.json` next to a subagent's transcript.
    private func meta(_ url: URL) -> [String: Any] {
        guard agent == .claude,
              let d = try? Data(contentsOf: url.deletingPathExtension().appendingPathExtension("meta.json")) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
    }

    private func summary() -> InspectSummary {
        let now = Date()
        var conversations = [InspectConversation(id: "main", name: "Main", model: main.facts.model, state: main.state(now: now),
                                                 lastActivity: main.lastActivity, parent: nil, file: file)]
        var tasks = InspectTasks(todos: main.todos.map { t in
            var t = t
            t.text = AgentSecrets.mask(t.text)
            return t
        })
        var shells = Array(main.shells.values)
        var files = [InspectFile(url: file, bytes: main.size)]
        var logs = [main]
        for (id, log) in subs.sorted(by: { ($0.value.started ?? .distantPast, $0.key) < ($1.value.started ?? .distantPast, $1.key) }) {
            let meta = meta(log.url)
            let name = AgentSecrets.mask(meta["name"] as? String ?? meta["description"] as? String ?? log.facts.title ?? id)
            // A subagent spawned by a subagent names the tool call that made it.
            let toolUse = meta["toolUseId"] as? String
            let parent = subs.first { other in toolUse != nil && other.key != id && other.value.steps.contains { $0.callID == toolUse } }?.key
            var state = log.state(now: now)
            // The parent's tool call failed: so did the subagent.
            if let toolUse, main.steps.contains(where: { $0.callID == toolUse && $0.value.isError }) { state = .failed }
            conversations.append(InspectConversation(id: id, name: name, model: log.facts.model, state: state,
                                                     lastActivity: log.lastActivity, parent: parent ?? "main", file: log.url))
            if state == .running { tasks.live.append(InspectLive(id: id, kind: .subagent, title: name, since: log.started)) }
            shells += log.shells.values
            files.append(InspectFile(url: log.url, bytes: log.size))
            logs.append(log)
        }
        tasks.live += shells.sorted { $0.id < $1.id }.map { s in
            var s = s
            s.title = AgentSecrets.mask(s.title)
            return s
        }
        var byModel: [String: [InspectLog.Call]] = [:]
        for l in logs { for c in l.calls where c.tokens != InspectTokens() { byModel[c.model, default: []].append(c) } }
        let usage = byModel.sorted { $0.key < $1.key }.map { model, calls in
            InspectModelUsage(model: model, calls: calls.count, tokens: calls.reduce(InspectTokens()) { $0 + $1.tokens },
                              cost: InspectLog.total(calls.map(\.cost)))
        }
        let f = main.facts
        let overview = InspectOverview(
            sessionID: f.sessionID, agent: agent, model: f.model, effort: f.effort, provider: f.provider,
            location: f.location, branch: f.branch, version: f.version, started: main.started,
            lastActivity: logs.compactMap(\.lastActivity).max(), files: files, usage: usage)
        let latest = main.steps.last.map { AgentSecrets.mask($0.value.detail.isEmpty ? $0.value.title : $0.value.title + ": " + $0.value.detail) }
        return InspectSummary(conversations: conversations, overview: overview, tasks: tasks, latestStep: latest)
    }

    public func trace(conversation: String = "main") -> InspectTrace {
        log(conversation)?.trace() ?? InspectTrace(totals: InspectTotals(), requests: [], runs: [])
    }

    public func steps(conversation: String = "main") -> [InspectStep] {
        if conversation == "main" { return main.maskedSteps() }
        return subs[conversation]?.maskedSteps() ?? []
    }

    public func stepContent(_ id: Int, conversation: String = "main") -> InspectStepContent? {
        log(conversation)?.content(step: id)
    }

    public func prompt(conversation: String = "main") -> InspectPrompt {
        if conversation == "main" { return main.prompt() }
        if let p = subs[conversation]?.prompt() { return p }
        var empty = InspectLog(url: file, agent: agent)
        return empty.prompt()
    }

    public func context(conversation: String = "main") -> InspectContext {
        (log(conversation) ?? InspectLog(url: file, agent: agent)).context()
    }

    public func entries(conversation: String = "main") -> [InspectEntry] { log(conversation)?.entries() ?? [] }

    /// `id` is `InspectEntry.id`.
    public func entryJSON(_ id: Int, conversation: String = "main") -> String? { log(conversation)?.entryJSON(id) }
}
