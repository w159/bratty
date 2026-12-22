import BrattyProjects
import Darwin
import Foundation

public struct ProcessInfoRow: Identifiable, Equatable, Sendable {
    public var id: Int32 { pid }
    public var pid, parent: Int32
    /// 1: a child of the shell.
    public var depth: Int
    public var name: String
    public var arguments: [String]
    /// Percent of one core since the previous snapshot; without one, the average since the start.
    public var cpu: Double
    public var cpuTime: Double
    public var memory: Int64
    public var started: Date
    /// Listening TCP ports.
    public var ports: [Int]

    public var isTmuxClient: Bool {
        (arguments.first.map { ($0 as NSString).lastPathComponent } ?? name).hasPrefix("tmux")
    }
}

public struct ProcessSnapshot: Equatable, Sendable {
    public var taken: Date
    /// Each parent before its children.
    public var processes: [ProcessInfoRow]
}

public struct TmuxWindowView: Identifiable, Equatable, Sendable {
    public var id, name: String
    public var panes: [TmuxPaneInfo]
}

public struct TmuxSessionView: Identifiable, Equatable, Sendable {
    public var id, name: String
    public var windows: [TmuxWindowView]
}

public struct TmuxView: Equatable, Sendable {
    public var socket: String
    /// The session this client is attached to.
    public var currentSession: String?
    public var sessions: [TmuxSessionView]
}

/// libproc and sysctl only: no `ps`, no `lsof`. Blocking; call off the main thread.
public enum ProcessTree {
    public static func snapshot(of shellPID: Int32, previous: ProcessSnapshot? = nil) -> ProcessSnapshot {
        let now = Date()
        var children: [Int32: [(pid: Int32, info: proc_bsdinfo)]] = [:]
        var pids = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        for pid in pids.prefix(max(0, Int(count))) where pid > 0 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { continue }
            children[Int32(bitPattern: info.pbi_ppid), default: []].append((pid, info))
        }
        let before = Dictionary((previous?.processes ?? []).map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        var rows: [ProcessInfoRow] = [], seen: Set<Int32> = [shellPID]
        func walk(_ parent: Int32, depth: Int) {
            for child in (children[parent] ?? []).sorted(by: { $0.pid < $1.pid }) where seen.insert(child.pid).inserted {
                var row = row(child.pid, child.info, parent: parent, depth: depth, now: now)
                if let old = before[row.pid], old.started == row.started, let then = previous?.taken, now > then {
                    row.cpu = max(0, row.cpuTime - old.cpuTime) / now.timeIntervalSince(then) * 100
                }
                rows.append(row)
                walk(child.pid, depth: depth + 1)
            }
        }
        walk(shellPID, depth: 1)
        return ProcessSnapshot(taken: now, processes: rows)
    }

    /// The ancestor of `pid` (or itself) that `app` started: a pane's shell (or its `login`),
    /// found from the pane's foreground process. `pid` itself when `app` is not above it.
    public static func root(of pid: Int32, under app: Int32 = getpid()) -> Int32 {
        var current = pid
        for _ in 0..<32 {
            guard let parent = bsdinfo(current).map({ Int32(bitPattern: $0.pbi_ppid) }), parent > 1 else { break }
            if parent == app { return current }
            current = parent
        }
        return pid
    }

    /// One process as a row; nil when it is gone.
    public static func process(_ pid: Int32) -> ProcessInfoRow? {
        bsdinfo(pid).map { row(pid, $0, parent: Int32(bitPattern: $0.pbi_ppid), depth: 0, now: Date()) }
    }

    private static func bsdinfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        return pid > 0 && proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private static let secondsPerTick: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(base.numer) / Double(base.denom) / 1e9
    }()

    private static func row(_ pid: Int32, _ info: proc_bsdinfo, parent: Int32, depth: Int, now: Date) -> ProcessInfoRow {
        var task = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.stride)
        if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) != size { task = proc_taskinfo() }
        let cpuTime = Double(task.pti_total_user + task.pti_total_system) * secondsPerTick
        let started = Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6)
        let name = withUnsafeBytes(of: info.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let short = withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return ProcessInfoRow(pid: pid, parent: parent, depth: depth, name: name.isEmpty ? short : name,
                              arguments: arguments(pid).arguments,
                              cpu: cpuTime / max(1, now.timeIntervalSince(started)) * 100, cpuTime: cpuTime,
                              memory: Int64(clamping: task.pti_resident_size), started: started, ports: ports(pid))
    }

    /// KERN_PROCARGS2: argc, the executable path, padding, argc arguments, then the environment.
    static func arguments(_ pid: Int32) -> (arguments: [String], environment: [String]) {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return ([], []) }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return ([], []) }
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = 4
        while i < size && buffer[i] != 0 { i += 1 }
        while i < size && buffer[i] == 0 { i += 1 }
        let strings = buffer[i..<size].split(separator: 0, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        let n = max(0, min(argc, strings.count))
        return (Array(strings.prefix(n)), strings.dropFirst(n).filter { !$0.isEmpty })
    }

    private static func ports(_ pid: Int32) -> [Int] {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bytes > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, bytes)
        var out: Set<Int> = []
        for fd in fds.prefix(max(0, Int(got) / stride)) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var s = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.stride)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &s, size) == size,
                  s.psi.soi_kind == Int32(SOCKINFO_TCP),
                  s.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
            let port = UInt16(truncatingIfNeeded: s.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport)
            out.insert(Int(UInt16(bigEndian: port)))
        }
        return out.sorted()
    }

    // MARK: - tmux

    /// The socket a client's command line names (-S path, -L name, else "default").
    static func tmuxSocket(arguments: [String], environment: [String], user: uid_t = getuid()) -> String {
        var name = "default"
        var i = 1
        while i < arguments.count, arguments[i].hasPrefix("-"), arguments[i] != "--" {
            let a = arguments[i]
            let flag = a.prefix(2)
            if flag == "-S" || flag == "-L" || flag == "-f" || flag == "-c" || flag == "-T" {
                var value = String(a.dropFirst(2))
                if value.isEmpty, i + 1 < arguments.count {
                    i += 1
                    value = arguments[i]
                }
                if flag == "-S" { return value }
                if flag == "-L" { name = value }
            }
            i += 1
        }
        let base = environment.first { $0.hasPrefix("TMUX_TMPDIR=") }.map { String($0.dropFirst(12)) } ?? ""
        return "\(base.isEmpty ? "/private/tmp" : base)/tmux-\(user)/\(name)"
    }

    /// The sessions, windows and panes of the server a tmux client talks to. Read only.
    public static func tmux(for client: ProcessInfoRow, tmux: String, timeout: TimeInterval = 2) async -> TmuxView? {
        let raw = arguments(client.pid)
        var socket = tmuxSocket(arguments: client.arguments, environment: raw.environment)
        // A relative -S is relative to the client's folder, which is not ours.
        guard socket.hasPrefix("/") else { return nil }
        socket = (socket as NSString).standardizingPath
        var st = stat()
        guard lstat(socket, &st) == 0, st.st_mode & S_IFMT == S_IFSOCK, st.st_uid == getuid() else { return nil }
        let separator = TmuxStatus.makeSeparator()
        func call(_ args: [String]) async -> String? {
            let result = try? await Command.run(tmux, ["-u", "-S", socket] + args,
                                                environment: ProcessInfo.processInfo.environment, timeout: timeout)
            guard let result, result.status == 0, !result.timedOut else { return nil }
            return String(decoding: result.out, as: UTF8.self)
        }
        guard let list = await call(["list-panes", "-a", "-F", TmuxStatus.format(separator: separator)]) else { return nil }
        let clients = await call(["list-clients", "-F", "#{client_pid} #{session_id}"]) ?? ""
        var current: String?
        for entry in clients.split(separator: "\n") {
            let f: [Substring] = entry.split(separator: " ")
            if f.count == 2, Int32(f[0]) == client.pid { current = String(f[1]) }
        }
        return TmuxView(socket: socket, currentSession: current,
                        sessions: sessions(TmuxStatus.parse(list, separator: separator)))
    }

    static func sessions(_ panes: [TmuxPaneInfo]) -> [TmuxSessionView] {
        func number(_ id: String) -> Int { Int(id.dropFirst()) ?? 0 }
        let bySession: [String: [TmuxPaneInfo]] = Dictionary(grouping: panes, by: \.session)
        let sessions: [TmuxSessionView] = bySession.map { id, group -> TmuxSessionView in
            let byWindow: [String: [TmuxPaneInfo]] = Dictionary(grouping: group, by: \.window)
            let windows: [TmuxWindowView] = byWindow.map { window, panes in
                TmuxWindowView(id: window, name: panes[0].windowName, panes: panes)
            }
            return TmuxSessionView(id: id, name: group[0].sessionName,
                                   windows: windows.sorted { number($0.id) < number($1.id) })
        }
        return sessions.sorted { number($0.id) < number($1.id) }
    }
}
