import BrattyInspect
import BrattySessions
import Foundation

/// What one session file says about the agent writing it.
struct WatchedSession {
    var agent: InspectAgent
    /// Its pane; nil: it runs outside Bratty.
    var paneID: String?
    var summary: InspectSummary
    var context: Int?
}

extension DashboardModel {
    /// An agent outside Bratty counts as active while its file was written this recently.
    static let activeWindow: TimeInterval = 600

    /// Every open agent: Bratty's panes first (their hooks know best), then the ones outside.
    func liveRows() -> [LiveRow] {
        guard let controller else { return [] }
        let byPane = Dictionary(watched.values.compactMap { w in w.paneID.map { ($0, w) } }, uniquingKeysWith: { a, _ in a })
        let alone = Set(watched.filter { $0.value.paneID == nil }.keys)
        let titles = alone.isEmpty ? [:] : Dictionary(sessions.filter { alone.contains($0.path.path) }.map { ($0.path.path, HistoryModel.title($0)) },
                                                      uniquingKeysWith: { a, _ in a })
        let inside = panes.compactMap { pane -> LiveRow? in
            let agent = controller.agent(in: pane)
            guard let name = agent?.rawValue ?? pane.agentName else { return nil }
            let seen = byPane[pane.id]
            var state: LiveRow.State = switch pane.display {
            case .needsInput: .needsYou
            case .failed: .failed
            case .running: .working
            case .done: .done
            case .idle: .idle
            }
            // An agent that does not report to Bratty: its session file says whether it works.
            if state == .idle, pane.agentName == nil, let seen { state = Self.state(seen.summary) }
            let detail = pane.display.detail ?? (state == .working ? seen?.summary.latestStep : nil)
            return row(pane.id, pane: pane.id, agent: name, cwd: pane.cwd, title: pane.sessionTitle ?? pane.terminalTitle ?? "",
                       state: state, detail: detail,
                       since: pane.agentName != nil && pane.stateChangedAt > .distantPast ? pane.stateChangedAt : seen?.summary.overview.lastActivity,
                       context: pane.contextTokens ?? seen?.context, seen: seen)
        }
        let outside = watched.filter { $0.value.paneID == nil }.map { path, w in
            row(path, pane: nil, agent: w.agent.rawValue, cwd: w.summary.overview.location, title: titles[path] ?? "",
                state: Self.state(w.summary), detail: w.summary.latestStep, since: w.summary.overview.lastActivity,
                context: w.context, seen: w)
        }.sorted { ($0.since ?? .distantPast) > ($1.since ?? .distantPast) }
        return inside + outside
    }

    private func row(_ id: String, pane: String?, agent: String, cwd: String?, title: String, state: LiveRow.State,
                     detail: String?, since: Date?, context: Int?, seen: WatchedSession?) -> LiveRow {
        let word = switch state {
        case .needsYou: "Needs input"
        case .failed: "Failed"
        case .working: "Working"
        case .done: "Finished"
        case .idle: "Idle"
        }
        return LiveRow(id: id, paneID: pane, agent: agent, project: cwd.map { ($0 as NSString).lastPathComponent } ?? "",
                       title: plainText(title), doing: plainText(detail ?? word), since: since, context: context, path: cwd,
                       state: state, todos: seen?.summary.tasks.todos ?? [], side: seen?.summary.tasks.live ?? [])
    }

    private static func state(_ summary: InspectSummary) -> LiveRow.State {
        switch summary.conversations.first?.state {
        case .running: .working
        case .done: .done
        case .failed: .failed
        case .idle, nil: .idle
        }
    }

    /// Open to-dos of all active agents.
    var activeTaskCount: Int { live.reduce(0) { $0 + $1.todos.count { !$0.isDone } } }

    /// Reads what the active agents' session files gained since the last time.
    func refreshAgents() async {
        guard let controller, sampleLive == nil, !watching else { return }
        watching = true
        defer { watching = false }
        var files: [String: (agent: InspectAgent, pane: String?)] = [:]
        for pane in panes {
            if let agent = controller.agent(in: pane), let path = controller.sessionFile(of: pane) { files[path] = (agent, pane.id) }
        }
        let paths = controller.paths
        let roots: [(InspectAgent, URL)] = [(.claude, paths.claudeProjects)]
            + paths.piRoots.compactMap { agent, root in InspectAgent(rawValue: agent.rawValue).map { ($0, root) } }
        let codex = paths.codexHome, since = Date().addingTimeInterval(-Self.activeWindow)
        let recent = await Task.detached(priority: .utility) {
            roots.flatMap { agent, root in AgentSessionFiles.recent(in: root, since: since).map { (agent, $0.path) } }
                + AgentSessionFiles.recentCodex(in: codex, since: since).map { (.codex, $0.path) }
        }.value
        for (agent, path) in recent where files[path] == nil { files[path] = (agent, nil) }
        var next: [String: WatchedSession] = [:]
        for (path, file) in files {
            let reader = readers[path] ?? SessionInspector(file: URL(fileURLWithPath: path), agent: file.agent)
            readers[path] = reader
            let summary = await reader.refresh()
            let last = await reader.context().lastRequest
            next[path] = WatchedSession(agent: file.agent, paneID: file.pane, summary: summary, context: last?.input)
        }
        readers = readers.filter { files[$0.key] != nil }
        watched = next
    }

    /// Sessions and usage, while the window stays open.
    func refreshActivity() async {
        if sampleSessions == nil { controller?.history.scheduleRefresh() }
        await loadUsage()
    }
}
