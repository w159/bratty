import Darwin
import Foundation

/// One child process: argument array (never a shell), both pipes drained together so a big output
/// cannot deadlock, and a deadline that kills the whole process group (ssh, hooks and all).
package enum Command {
    package struct Result: Sendable {
        package var status: Int32
        package var out: Data
        package var err: Data
        package var timedOut: Bool
    }

    package static func run(_ executable: String, _ arguments: [String], environment: [String: String],
                    timeout: TimeInterval, cap: Int = 16 << 20) async throws -> Result {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Swift.Result {
                    try blocking(executable, arguments, environment: environment, timeout: timeout, cap: cap)
                })
            }
        }
    }

    private static func blocking(_ executable: String, _ arguments: [String], environment: [String: String],
                                 timeout: TimeInterval, cap: Int) throws -> Result {
        var out: [Int32] = [0, 0], err: [Int32] = [0, 0]
        guard pipe(&out) == 0 else { throw POSIXError(.EMFILE) }
        guard pipe(&err) == 0 else {
            close(out[0]); close(out[1])
            throw POSIXError(.EMFILE)
        }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_adddup2(&actions, err[1], 2)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // CLOEXEC_DEFAULT: a parallel command's pipe must not stay open in this child.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &actions, &attr, argv, envp)
        close(out[1]); close(err[1])
        defer { close(out[0]); close(err[0]) }
        guard rc == 0 else { throw POSIXError(POSIXErrorCode(rawValue: rc) ?? .EIO) }

        var fds = [pollfd(fd: out[0], events: Int16(POLLIN), revents: 0),
                   pollfd(fd: err[0], events: Int16(POLLIN), revents: 0)]
        var data = [Data(), Data()]
        var buffer = [UInt8](repeating: 0, count: 65536)
        let deadline = Date().addingTimeInterval(timeout)
        var status: Int32 = 0
        var exited: Date?
        var timedOut = false
        while true {
            if exited == nil, waitpid(pid, &status, WNOHANG) == pid { exited = Date() }
            // Something left behind (ssh ControlPersist) may hold the pipes open after git ends.
            if let exited, fds.allSatisfy({ $0.fd < 0 }) || Date().timeIntervalSince(exited) > 0.5 { break }
            if exited == nil, Date() > deadline {
                timedOut = true
                kill(-pid, SIGKILL)
                waitpid(pid, &status, 0)
                break
            }
            guard poll(&fds, 2, fds.allSatisfy({ $0.fd < 0 }) ? 2 : 20) > 0 else { continue }
            for i in 0..<2 where fds[i].revents != 0 {
                let n = read(fds[i].fd, &buffer, buffer.count)
                if n > 0 {
                    data[i].append(contentsOf: buffer[0..<min(n, max(0, cap - data[i].count))])
                } else if n == 0 || errno != EINTR {
                    fds[i].fd = -1
                }
            }
        }
        let code = status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        return Result(status: code, out: data[0], err: data[1], timedOut: timedOut)
    }
}
