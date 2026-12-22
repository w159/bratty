import Foundation
import Observation

// Watches the user's tmux servers: no socket, no process. With sockets: every 5 s (30 s relaxed),
// not while the window is hidden, off the main thread, one query in flight per socket.
// The one thing it changes on a server: BRATTY_PANE_ID is appended to `update-environment`, so a
// later `new-session` records the Bratty pane that made it.

struct TmuxSession: Equatable, Identifiable {
    var socket: String
    var sessionID: String
    var name: String
    var owner: TmuxOwner
    var panes: [TmuxPaneInfo]
    var id: String { socket + " " + sessionID }
    /// The pane the menu describes: the active one.
    var shown: TmuxPaneInfo? { panes.first { $0.active } ?? panes.first }
    var activity: Date { panes.map(\.activity).max() ?? .distantPast }
}

@MainActor @Observable
final class TmuxMonitor {
    /// The Settings key (default on).
    nonisolated static let settingKey = "tmuxVisibility"
    nonisolated static let settingNote = "Shows tmux sessions under the workspace that started them. "
        + "Bratty adds BRATTY_PANE_ID to the update-environment option of running tmux servers."

    private(set) var sessions: [TmuxSession] = []
    /// Panes that disappeared since the menu was last opened, per workspace.
    private(set) var finished: [String: Int] = [:]

    /// The workspace a pane is in now; nil once the pane is closed.
    @ObservationIgnored var workspaceOf: (String) -> String? = { _ in nil }
    @ObservationIgnored var directories: [String]
    @ObservationIgnored let tmux: String?
    /// Seconds between polls; nil: not polling.
    @ObservationIgnored private(set) var interval: TimeInterval?
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var enabled = true
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var servers: [String: Server] = [:]
    /// Sockets that answered "no server running", with their modification date then.
    @ObservationIgnored private var silent: [String: Date] = [:]
    @ObservationIgnored private var lastWorkspace: [String: String] = [:]

    private struct Server {
        var pid: Int32
        var owners: [String: TmuxOwner]
        var sessions: [TmuxSession]
    }

    private enum Result: Sendable {
        case failed, gone, noServer
        case ok(pid: Int32, panes: [TmuxPaneInfo], owners: [String: TmuxOwner])
    }

    var idle: Bool { inFlight.isEmpty }

    init(directories: [String]? = nil, tmux: String? = nil) {
        self.directories = directories ?? Self.defaultDirectories()
        self.tmux = tmux ?? Self.findTmux()
    }

    /// The default socket directory (and Bratty's own TMUX_TMPDIR's). Headless runs watch nothing:
    /// a test must never touch the user's server.
    nonisolated static func defaultDirectories(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        if environment["BRATTY_HEADLESS"] == "1" { return [] }
        var bases = ["/private/tmp"]
        if let t = environment["TMUX_TMPDIR"], !t.isEmpty, t != "/tmp", t != "/private/tmp" { bases.append(t) }
        return bases.map { "\($0)/tmux-\(getuid())" }
    }

    nonisolated static func findTmux() -> String? {
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return (path + ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin"])
            .filter { $0.hasPrefix("/") }.map { $0 + "/tmux" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Socket files in `directories`. Listing only, no process. A directory counts only when it is a
    /// real one of `user` that nobody else can enter; a socket only when `user` owns it.
    nonisolated static func sockets(in directories: [String], user: uid_t = getuid()) -> [String] {
        directories.flatMap { dir -> [String] in
            var top = stat()
            guard lstat(dir, &top) == 0, top.st_mode & S_IFMT == S_IFDIR, top.st_uid == user,
                  top.st_mode & 0o077 == 0 else { return [] }
            return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted().compactMap { name -> String? in
                let path = dir + "/" + name
                var info = stat()
                // (a name with control characters would end up typed into a shell)
                guard TmuxStatus.clean(path, limit: 1024) == path,
                      lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == user else { return nil }
                return path
            }
        }
    }

    // MARK: - Polling

    /// Call whenever the window's visibility, the power state or the setting changes; cheap to repeat.
    func sync(shown: Bool, relaxed: Bool, enabled: Bool = true) {
        self.enabled = enabled
        if !enabled {
            servers = [:]
            silent = [:]
            if !sessions.isEmpty { sessions = [] }
            if !finished.isEmpty { finished = [:] }
        }
        guard enabled, shown, tmux != nil else {
            timer?.cancel()
            timer = nil
            interval = nil
            return
        }
        let every: TimeInterval = relaxed ? 30 : 5
        guard interval != every else { return }
        let fresh = timer == nil
        if fresh {
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.tick() } }
            timer = t
        }
        interval = every
        timer?.schedule(deadline: fresh ? .now() : .now() + every, repeating: every,
                        leeway: relaxed ? .seconds(3) : .milliseconds(500))
        if fresh { timer?.resume() }
    }

    func stop() { sync(shown: false, relaxed: true) }

    func tick() {
        guard enabled, let tmux else { return }
        let found = Self.sockets(in: directories)
        // A socket that is gone took its server with it.
        for socket in servers.keys where !found.contains(socket) && !inFlight.contains(socket) { apply(.gone, socket: socket) }
        silent = silent.filter { found.contains($0.key) }
        for socket in found where !inFlight.contains(socket) {
            // Read before the query: a change during it is tried again.
            let modified = (try? FileManager.default.attributesOfItem(atPath: socket))?[.modificationDate] as? Date
            if let modified, silent[socket] == modified { continue }
            inFlight.insert(socket)
            let pid = servers[socket]?.pid
            let owners = servers[socket]?.owners ?? [:]
            DispatchQueue.global(qos: .utility).async {
                let result = Self.query(tmux: tmux, socket: socket, knownPID: pid, known: owners)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.inFlight.remove(socket)
                        guard self.enabled else { return }
                        if case .noServer = result { self.silent[socket] = modified } else { self.silent[socket] = nil }
                        self.apply(result, socket: socket)
                    }
                }
            }
        }
    }

    private nonisolated static func query(tmux: String, socket: String, knownPID: Int32?, known: [String: TmuxOwner]) -> Result {
        func call(_ args: [String]) -> (status: Int32, out: String) { run(tmux, ["-u", "-S", socket] + args) }
        let separator = TmuxStatus.makeSeparator()
        let list = call(["list-panes", "-a", "-F", TmuxStatus.format(separator: separator)])
        guard list.status == 0 else { return TmuxStatus.isNoServer(list.out) ? .noServer : .failed }
        let panes = TmuxStatus.parse(list.out, separator: separator)
        guard let pid = panes.first?.serverPID else { return .gone }
        var owners = pid == knownPID ? known : [:]
        if pid != knownPID {
            // Once per server, and only if absent.
            let have = call(["show-options", "-gv", "update-environment"])
            guard have.status == 0 else { return .failed }
            if !have.out.split(whereSeparator: \.isWhitespace).contains("BRATTY_PANE_ID"),
               call(["set-option", "-ga", "update-environment", "BRATTY_PANE_ID"]).status != 0 { return .failed }
        }
        var global: String??
        for session in Set(panes.map(\.session)) where owners[session] == nil {
            // The first answer is kept: a later attach (without -E) rewrites the session's variable.
            let own = call(["show-environment", "-t", session, "BRATTY_PANE_ID"])
            if own.status == 0, let value = TmuxStatus.paneID(environment: own.out) {
                owners[session] = TmuxOwner(paneID: value)
            } else if own.out.contains("unknown variable") {
                if global == nil {
                    let g = call(["show-environment", "-g", "BRATTY_PANE_ID"])
                    global = .some(g.status == 0 ? (TmuxStatus.paneID(environment: g.out) ?? nil) : nil)
                }
                let value = global ?? nil
                owners[session] = TmuxOwner(paneID: value, probably: value != nil)
            }
        }
        return .ok(pid: pid, panes: panes, owners: owners)
    }

    /// stdout and stderr together; killed after `timeout`.
    nonisolated static func run(_ path: String, _ args: [String], timeout: TimeInterval = 2) -> (status: Int32, out: String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, "") }
        let pid = process.processIdentifier
        let killer = DispatchWorkItem { kill(pid, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        return (process.terminationReason == .exit ? process.terminationStatus : -1, String(decoding: data, as: UTF8.self))
    }

    private func apply(_ result: Result, socket: String) {
        let old = servers[socket]
        switch result {
        case .failed: return  // keep what was last seen
        case .gone, .noServer:
            count(finishedIn: old, remaining: [])
            servers[socket] = nil
        case let .ok(pid, panes, owners):
            count(finishedIn: old, remaining: old?.pid == pid ? Set(panes.map(\.pane)) : [])
            let list = Dictionary(grouping: panes, by: \.session).map { id, group in
                TmuxSession(socket: socket, sessionID: id, name: group[0].sessionName,
                            owner: owners[id] ?? TmuxOwner(), panes: group)
            }.sorted { $0.sessionID.localizedStandardCompare($1.sessionID) == .orderedAscending }
            servers[socket] = Server(pid: pid, owners: owners.filter { owner in list.contains { $0.sessionID == owner.key } },
                                     sessions: list)
        }
        let all = servers.keys.sorted().flatMap { servers[$0]!.sessions }
        for s in all { _ = workspace(of: s) }  // remember it while the pane is open
        if all != sessions { sessions = all }
    }

    private func count(finishedIn old: Server?, remaining: Set<String>) {
        for session in old?.sessions ?? [] {
            guard let ws = workspace(of: session) else { continue }
            let gone = session.panes.filter { !$0.dead && !remaining.contains($0.pane) }.count
            if gone > 0 { finished[ws, default: 0] += gone }
        }
    }

    // MARK: - What the views ask

    /// The creator's workspace now; a closed pane keeps the last one.
    func workspace(of session: TmuxSession) -> String? {
        guard let pane = session.owner.paneID else { return nil }
        if let now = workspaceOf(pane) {
            lastWorkspace[pane] = now
            return now
        }
        return lastWorkspace[pane]
    }

    func sessions(in workspace: String) -> [TmuxSession] { sessions.filter { self.workspace(of: $0) == workspace } }
    /// Sessions no workspace of `open` owns.
    func unowned(open: Set<String>) -> [TmuxSession] {
        sessions.filter { s in workspace(of: s).map { !open.contains($0) } ?? true }
    }

    /// "tmux: 2 sessions, 5 panes, 1 done"; nil: nothing to show.
    func line(workspace: String) -> String? {
        let mine = sessions(in: workspace)
        let panes = mine.flatMap(\.panes)
        let done = panes.filter(\.dead).count + (finished[workspace] ?? 0)
        guard !mine.isEmpty || done > 0 else { return nil }
        func n(_ count: Int, _ word: String) -> String { "\(count) \(word)\(count == 1 ? "" : "s")" }
        return "tmux: \(n(mine.count, "session")), \(n(panes.count, "pane"))" + (done > 0 ? ", \(done) done" : "")
    }

    /// The menu was opened: vanished panes have been seen.
    func acknowledge(workspace: String) { finished[workspace] = nil }

    // MARK: - Watch / Attach

    /// -E keeps the session's recorded pane. ignore-size holds only beside a client without it: a
    /// watcher that is a session's only client gives the window its size.
    func watchArguments(_ s: TmuxSession) -> [String]? {
        tmux.map { [$0, "-S", s.socket, "attach", "-E", "-f", "read-only,ignore-size", "-t", s.sessionID] }
    }

    func attachArguments(_ s: TmuxSession) -> [String]? {
        tmux.map { [$0, "-S", s.socket, "attach", "-E", "-t", s.sessionID] }
    }

    /// `argv` as a shell line.
    nonisolated static func commandLine(_ argv: [String]) -> String {
        argv.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    }
}
