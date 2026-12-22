import AppKit

// ssh inside a LOCAL tmux: the pane's foreground process is only the tmux client, so ssh is a child of the
// server's pane. Asked when a link is clicked, never polled.

/// What a link from a tmux client's pane goes through.
enum TmuxLink: Equatable, Sendable {
    case local, ssh(SSHDestination)
    /// tmux could not be asked while an ssh runs under a tmux server, or the window's panes disagree.
    case unknown
}

enum TmuxSSH {
    /// The tmux client in a pane's foreground process group. Cheap: fine on the main thread.
    static func client(foregroundPID group: pid_t) -> pid_t? {
        guard group > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: 256)
        let n = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(group), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(max(0, Int(n) / MemoryLayout<pid_t>.size)).first { $0 > 0 && isTmux($0) }
    }

    /// Runs processes: never on the main thread. `tmux` and `directories` are TmuxMonitor's.
    static func resolve(client: pid_t, tmux: String?, directories: [String]) -> TmuxLink {
        if let tmux {
            for socket in TmuxMonitor.sockets(in: directories) {
                let list = TmuxMonitor.run(tmux, ["-u", "-S", socket, "list-clients", "-F", "#{client_pid} #{window_id}"])
                guard list.status == 0 else { continue }
                for line in list.out.split(separator: "\n") {
                    let fields = line.split(separator: " ")
                    guard fields.count == 2, pid_t(fields[0]) == client else { continue }
                    // The click does not say which pane of a split window: they all have to agree.
                    let panes = TmuxMonitor.run(tmux, ["-u", "-S", socket, "list-panes", "-t", String(fields[1]),
                                                       "-F", "#{pane_pid}"])
                    guard panes.status == 0 else { return .unknown }
                    let answers = Set(panes.out.split(separator: "\n").map { shell -> SSHDestination? in
                        // What runs in the foreground of that tmux pane's terminal.
                        let group = pid_t(shell).flatMap(info).map { pid_t($0.e_tpgid) } ?? 0
                        return SSHSession.linkDestination(foregroundPID: group)
                    })
                    guard answers.count == 1, let answer = answers.first else { return .unknown }
                    return answer.map(TmuxLink.ssh) ?? .local
                }
            }
        }
        return sshRunsUnderTmux() ? .unknown : .local
    }

    private static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var out = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &out, size) == size ? out : nil
    }

    private static func isTmux(_ pid: pid_t) -> Bool {
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        let text = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return (text as NSString).lastPathComponent == "tmux"
    }

    private static func sshRunsUnderTmux() -> Bool {
        var pids = [pid_t](repeating: 0, count: 8192)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(max(0, Int(n))).contains { pid in
            guard pid > 0, let argv = ClaudeProcess.arguments(pid),
                  SSHSession.destination(forArguments: argv) != nil else { return false }
            var current = pid
            for _ in 0..<32 {
                guard let parent = info(current).map({ pid_t($0.pbi_ppid) }), parent > 1 else { return false }
                if isTmux(parent) { return true }
                current = parent
            }
            return false
        }
    }
}
