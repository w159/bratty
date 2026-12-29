import AppKit
import BrattyAgents
import BrattyInspect
import BrattyWorkspace

/// What the Terminals page keeps between ticks.
struct TerminalsCache {
    var snapshots: [String: ProcessSnapshot] = [:]
    var readers: [String: SessionInspector] = [:]
    var agentRows: [String: [TerminalNode]] = [:]
    var remote: [SSHDestination: TerminalRemote] = [:]
    var agent: (pid: Int32, cpuTime: Double, at: Date)?
    var reading = false
}

/// The tmux server of one ssh destination, as last asked.
public struct TerminalRemote: Sendable {
    public var asked: Date
    public var panes: [TmuxPaneInfo] = []
    /// Why there is nothing; empty when the server answered.
    public var problem = ""
    public init(asked: Date, panes: [TmuxPaneInfo] = [], problem: String = "") {
        (self.asked, self.panes, self.problem) = (asked, panes, problem)
    }
}

/// Builds the Terminals tree from what was read.
public enum TerminalTree {
    public struct Pane: Sendable {
        public var id, title, state: String
        public var processes: [ProcessInfoRow]
        /// Subagents and background shells of its agent session.
        public var agentRows: [TerminalNode]
        public init(id: String, title: String, state: String, processes: [ProcessInfoRow] = [], agentRows: [TerminalNode] = []) {
            (self.id, self.title, self.state, self.processes, self.agentRows) = (id, title, state, processes, agentRows)
        }
    }

    public static func roots(panes: [Pane], tmux: [(socket: String, panes: [TmuxPaneInfo])],
                             remote: [(SSHDestination, TerminalRemote)]) -> [TerminalNode] {
        func group(_ id: String, _ title: String, _ children: [TerminalNode]) -> TerminalNode {
            TerminalNode(id: "group/\(id)", kind: .group, title: title, children: children)
        }
        var out = panes.isEmpty ? [] : [group("panes", "Panes", panes.map(node))]
        let local = tmux.flatMap { TerminalTmux.nodes($0.panes, socket: $0.socket, ssh: nil) }
        if !local.isEmpty { out.append(group("tmux", "tmux on this Mac", local)) }
        for (destination, server) in remote {
            var children = TerminalTmux.nodes(server.panes, socket: "", ssh: destination)
            if !server.problem.isEmpty {
                children = [TerminalNode(id: "note/\(destination.destination)", kind: .note, title: server.problem)]
            }
            if !children.isEmpty { out.append(group("ssh/\(destination.destination)", "tmux on \(destination.displayName)", children)) }
        }
        return out
    }

    private static func node(_ pane: Pane) -> TerminalNode {
        // Shells and `login` without a port are the pane itself.
        let processes = pane.processes.filter { !$0.ports.isEmpty || !InspectorAdapter.isShell($0) }.map { p in
            let line = p.arguments.isEmpty ? p.name : p.arguments.joined(separator: " ")
            return TerminalNode(id: "\(pane.id)/\(p.pid)", kind: p.ports.isEmpty ? .process : .server,
                                // Masked before the cut: a secret cut in half is no longer recognized.
                                title: TmuxStatus.clean(AgentSecrets.mask(TmuxStatus.clean(line, limit: 4096)), limit: 200), since: p.started,
                                cpu: p.cpu, memory: Int(p.memory), port: p.ports.first,
                                target: .process(pid: p.pid, started: p.started))
        }
        return TerminalNode(id: pane.id, kind: .pane, title: pane.title, state: pane.state, target: .pane(pane.id),
                            children: pane.agentRows + processes)
    }

    /// The live subagents and background shells of a session.
    public static func agentRows(_ summary: InspectSummary, pane: String) -> [TerminalNode] {
        summary.tasks.live.filter { $0.kind == .subagent || $0.kind == .shell }.map {
            TerminalNode(id: "\(pane)/\($0.id)", kind: $0.kind == .shell ? .shell : .subagent,
                         title: $0.title, since: $0.since, target: .pane(pane))
        }
    }

    /// Why ssh could not list the sessions; nil: it could, or there is simply no server.
    public static func remoteProblem(status: Int32, output: String, host: String) -> String? {
        if status == 0 || TmuxStatus.isNoServer(output) || output.contains("command not found") { return nil }
        return "tmux on \(host) could not be asked: ssh did not connect without a password."
    }
}

extension InspectorPage {
    func refreshTerminals() {
        guard let controller, let id = context?.workspaceID,
              let workspace = controller.model.workspaces.first(where: { $0.id == id }) else {
            terminals.state = .noSession
            return
        }
        let panes = workspace.panes.map { pane in
            let title = pane.title.isEmpty ? (pane.cwd.map { ($0 as NSString).lastPathComponent } ?? "Terminal") : pane.title
            let state = pane.display.label
            return TerminalTree.Pane(id: pane.id, title: title, state: state.isEmpty ? "Idle" : state,
                                     processes: running.snapshots[pane.id]?.processes ?? [],
                                     agentRows: running.agentRows[pane.id] ?? [])
        }
        let local = controller.tmux.sessions.map { (socket: $0.socket, panes: $0.panes) }
        let destinations = Array(Set(workspace.panes.compactMap { SSHSession.destination(foregroundPID: $0.surface.foregroundPID) }))
            .sorted { $0.destination < $1.destination }
        terminals.roots = TerminalTree.roots(
            panes: panes, tmux: local,
            remote: destinations.compactMap { d in running.remote[d].map { (d, $0) } })
        terminals.state = .ready
        readRunning(workspace, destinations)
    }

    /// Reads processes, agent sessions and remote tmux off the main thread; the next tick shows them.
    private func readRunning(_ workspace: Workspace, _ destinations: [SSHDestination]) {
        guard !running.reading else { return }
        running.reading = true
        let shells = workspace.panes.map { ($0.id, $0.surface.foregroundPID, running.snapshots[$0.id]) }
        let sessions = workspace.panes.compactMap { pane in
            controller?.sessionFile(of: pane).map { (pane.id, $0, controller?.agent(in: pane) ?? .claude) }
        }
        // A server is asked at most every 20 seconds: this is someone else's machine.
        let ask = destinations.filter { (running.remote[$0]?.asked.timeIntervalSinceNow ?? -.infinity) < -20 }
        let app = getpid()
        Task { [weak self] in
            let snapshots = await Task.detached {
                Dictionary(uniqueKeysWithValues: shells.filter { $0.1 > 0 }.map { id, foreground, previous in
                    let root = ProcessTree.root(of: foreground, under: app)
                    var snapshot = ProcessTree.snapshot(of: root, previous: previous)
                    if let row = ProcessTree.process(root), !InspectorAdapter.isShell(row) {
                        snapshot.processes.insert(row, at: 0)
                    }
                    return (id, snapshot)
                })
            }.value
            self?.running.snapshots = snapshots
            for (pane, path, kind) in sessions {
                guard let self else { return }
                let reader = self.running.readers[path] ?? SessionInspector(
                    file: URL(fileURLWithPath: path), agent: kind)
                self.running.readers[path] = reader
                self.running.agentRows[pane] = TerminalTree.agentRows(await reader.refresh(), pane: pane)
            }
            for destination in ask {
                let answer = await Self.ask(destination)
                self?.running.remote[destination] = answer
            }
            self?.running.reading = false
        }
    }

    static var sshTool: String { SSHProcess.tool("BRATTY_SSH_BIN", "/usr/bin/ssh", nil) }

    static func ask(_ destination: SSHDestination) async -> TerminalRemote {
        let separator = TmuxStatus.makeSeparator()
        let arguments = TerminalTmux.ssh(destination, ["list-panes", "-a", "-F", TmuxStatus.format(separator: separator)], tty: false)
        var out = TerminalRemote(asked: Date())
        guard let result = try? await SSHProcess.run(sshTool, arguments) else {
            out.problem = "tmux on \(destination.displayName) could not be asked."
            return out
        }
        out.panes = TmuxStatus.parse(result.out, separator: separator)
        out.problem = TerminalTree.remoteProblem(status: result.status, output: result.err + result.out,
                                                 host: destination.displayName) ?? ""
        return out
    }

    func perform(_ action: TerminalAction, _ node: TerminalNode, _ name: String?) {
        guard let controller, let target = node.target else { return }
        let panes = controller.model.workspaces.flatMap(\.panes)
        switch target {
        case .pane(let id):
            guard let pane = panes.first(where: { $0.id == id }) else { return }
            if action == .goTo { controller.focus(pane) }
            if action == .end { controller.closePane(pane) }
        case .process(let pid, let started):
            // The id may have been given to another process since the row was drawn.
            if action == .end, ProcessTree.process(pid)?.started == started { kill(pid, SIGTERM) }
        case .tmux(let level, let id, let socket, let ssh):
            guard let arguments = TerminalTmux.arguments(action, level, id: id, name: name) else { return }
            let tmux = controller.tmux.tmux
            if let ssh {
                if action == .openInPane {
                    controller.runInSplit(TmuxMonitor.commandLine([Self.sshTool] + TerminalTmux.ssh(ssh, arguments, tty: true)))
                } else {
                    let remote = TerminalTmux.ssh(ssh, arguments, tty: false)
                    Task { [weak self] in
                        _ = try? await SSHProcess.run(Self.sshTool, remote)
                        self?.running.remote[ssh] = nil
                    }
                }
            } else if let tmux {
                // -E: attaching leaves the session's environment (who created it) alone.
                if action == .openInPane {
                    controller.runInSplit(TmuxMonitor.commandLine([tmux, "-u", "-S", socket, "attach", "-E", "-t", id]))
                } else {
                    Task.detached { _ = TmuxMonitor.run(tmux, ["-u", "-S", socket] + arguments) }
                }
            }
        }
        refreshTerminals()
    }
}
