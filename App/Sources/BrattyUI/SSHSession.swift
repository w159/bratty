import Foundation
import BrattyTerminal

/// Where a pane's `ssh` is connected: the destination as typed and the options that select the connection
/// (`-p`, `-l`, `-J`, `-F`, `-i`, `-o` pairs). Two equal values share one control socket.
public struct SSHDestination: Hashable, Sendable {
    public var destination: String
    public var options: [String]
    public init(destination: String, options: [String] = []) {
        self.destination = destination
        self.options = options
    }

    /// "user@host" (or the host alias).
    public var displayName: String {
        if destination.contains("@") { return destination }
        for (flag, value) in pairs {
            if flag == "-l" { return value + "@" + destination }
            if flag == "-o", let o = SSHSession.option(value), o.key == "user" { return o.value + "@" + destination }
        }
        return destination
    }

    private var pairs: [(String, String)] {
        stride(from: 0, to: options.count - 1, by: 2).map { (options[$0], options[$0 + 1]) }
    }

    /// The same options for `sftp`, where `-p` and `-l` mean other things.
    var sftpOptions: [String] {
        pairs.flatMap { flag, value -> [String] in
            switch flag {
            case "-p": return ["-o", "Port=" + value]
            case "-l": return ["-o", "User=" + value]
            default: return [flag, value]
            }
        }
    }

    /// `sftp` reads `host:path`, so an IPv6 address goes in brackets.
    var sftpDestination: String {
        let at = destination.lastIndex(of: "@")
        let host = at.map { String(destination[destination.index(after: $0)...]) } ?? destination
        guard host.contains(":"), !host.hasPrefix("[") else { return destination }
        return (at.map { String(destination[...$0]) } ?? "") + "[" + host + "]"
    }
}

/// Bratty's side of OpenSSH connection sharing: what a pane's shell is given, which destination a pane is on,
/// and whether its shared connection is alive. No credentials and no host key decisions are Bratty's.
public enum SSHSession {
    /// ssh's options that take a value (ssh.c's getopt string): the value is never mistaken for the host.
    private static let valueFlags: Set<Character> = Set("BbcDEeFIiJLlmOoPpQRSWw")
    /// `-o` keys that are about sharing (Bratty sets its own) or would break a file transfer.
    private static let droppedKeys: Set<String> = ["controlmaster", "controlpath", "controlpersist", "remotecommand",
                                                   "requesttty", "sessiontype", "stdinnull", "forkafterauthentication"]

    static func option(_ s: String) -> (key: String, value: String)? {
        let s = s.drop { $0.isWhitespace }
        let key = s.prefix { $0 != "=" && !$0.isWhitespace }
        guard !key.isEmpty else { return nil }
        let value = s.dropFirst(key.count).drop { $0 == "=" || $0.isWhitespace }
        return (key.lowercased(), String(value))
    }

    /// What a follow-up tab keeps: the switches and valued options that select or shape the connection.
    /// Not `-N -f -T -n`, forwards (a second one on the same port fails), tunnels or `-S -M` (sharing).
    private static let followSwitches: Set<Character> = Set("46AaCKkqtvXxYy")
    private static let followValueFlags: Set<Character> = Set("BbceIiJlmoPpF")
    private static let forwardKeys: Set<String> = ["localforward", "remoteforward", "dynamicforward"]

    /// The destination of an `ssh` argv (argv[0] included): the first hop only, the remote command dropped.
    /// nil: not ssh, no host, or not a session (`-O`, `-G`, `-V`, `-Q`).
    public static func destination(forArguments argv: [String]) -> SSHDestination? {
        session(forArguments: argv)?.destination
    }

    /// `destination(forArguments:)` plus the line that opens another session like it, ready to type (leading
    /// space: out of shell history; nil when an argument holds a control character). Relative `-i` / `-F`
    /// paths are made absolute against `directory`, that ssh's own.
    static func session(forArguments argv: [String], directory: String? = nil) -> (destination: SSHDestination, command: String?)? {
        guard let program = argv.first, (program as NSString).lastPathComponent == "ssh" else { return nil }
        var host: String?
        var options: [String] = []
        var follow: [String] = []
        var port: String?
        var optionsEnded = false
        var i = 1
        while i < argv.count {
            let a = argv[i]
            if !optionsEnded, a == "--" { optionsEnded = true; i += 1; continue }
            if !optionsEnded, a.count > 1, a.hasPrefix("-") {
                var rest = a.dropFirst()
                while let flag = rest.popFirst() {
                    if "OGVQs".contains(flag) { return nil }  // -s: a subsystem, such as scp's sftp
                    guard valueFlags.contains(flag) else {
                        if followSwitches.contains(flag) { follow.append("-\(flag)") }
                        continue
                    }
                    var value = String(rest)
                    rest = ""
                    if value.isEmpty {
                        i += 1
                        guard i < argv.count else { return nil }
                        value = argv[i]
                    }
                    if "iF".contains(flag), let directory, !directory.isEmpty, value != "none",
                       let c = value.first, !"/~%$".contains(c) {
                        value = directory + "/" + value
                    }
                    if flag == "o" {
                        if let o = option(value), !droppedKeys.contains(o.key) {
                            options += ["-o", value]
                            if !forwardKeys.contains(o.key) { follow += ["-o", value] }
                        }
                    } else {
                        if "plJFi".contains(flag) { options += ["-\(flag)", value] }
                        if followValueFlags.contains(flag) { follow += ["-\(flag)", value] }
                    }
                }
                i += 1
                continue
            }
            // ssh goes on reading options after the destination, up to the remote command.
            if host != nil { break }
            host = a
            i += 1
        }
        guard var destination = host else { return nil }
        follow.append(destination)  // as typed (an ssh:// URI keeps its port)
        // Another program's transport (git, scp, rsync) is not a session.
        let command = argv[i...].drop { $0 == "--" }.joined(separator: " ").split(separator: " ")
        if let first = command.first, first.hasPrefix("git-") || first == "scp"
            || first == "rsync" && command.dropFirst().first == "--server" { return nil }
        if destination.hasPrefix("ssh://") {
            guard let u = URLComponents(string: destination), let h = u.host, !h.isEmpty else { return nil }
            port = u.port.map(String.init)
            destination = (u.user.map { $0 + "@" } ?? "") + h
        }
        // It becomes an argument of ssh / sftp: never one they could read as an option.
        guard !destination.isEmpty, !destination.hasPrefix("-"),
              !destination.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.properties.generalCategory == .control })
        else { return nil }
        if let port { options += ["-p", port] }
        let typable = !argv.contains { $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }
        let line = typable ? " " + (["ssh"] + follow).map(ClaudeCommand.shellQuote).joined(separator: " ") + "\n" : nil
        return (SSHDestination(destination: destination, options: options), line)
    }

    /// The destination of the `ssh` in a pane's foreground process group (`SurfaceView.foregroundPID`), nil
    /// when something else runs there. Cheap (two sysctls), so callers may ask on the main thread.
    public static func destination(foregroundPID: pid_t) -> SSHDestination? {
        session(foregroundPID: foregroundPID)?.destination
    }

    static func session(foregroundPID: pid_t) -> (destination: SSHDestination, command: String?)? {
        ClaudeProcess.representative(ofGroup: foregroundPID).flatMap(session(pid:))
    }

    /// For links: also an ssh that a script, make and the like run in the foreground (not git's or rsync's).
    static func linkDestination(foregroundPID: pid_t) -> SSHDestination? {
        if let d = destination(foregroundPID: foregroundPID) { return d }
        guard foregroundPID > 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: 256)
        let n = proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(foregroundPID), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        // The oldest first: a jump host's ssh is its child.
        return pids.prefix(max(0, Int(n) / MemoryLayout<pid_t>.size)).filter { $0 > 0 }.sorted().lazy
            .compactMap { session(pid: $0)?.destination }.first
    }

    private static func session(pid: pid_t) -> (destination: SSHDestination, command: String?)? {
        guard let argv = ClaudeProcess.arguments(pid) else { return nil }
        // A relative `-i` / `-F` path is relative to that ssh's directory, not Bratty's.
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        var cwd: String?
        if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size {
            cwd = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        return session(forArguments: argv, directory: cwd)
    }

    /// A shared connection to `d` is alive (`ssh -O check`; nothing is sent to the host).
    public static func isShared(_ d: SSHDestination, controlDirectory: String? = BrattyPaths().sshControlDirectory(),
                                environment: [String: String]? = nil) async -> Bool {
        guard let dir = controlDirectory else { return false }
        let arguments = ["-O", "check", "-o", "ControlPath=\(dir)/%C", "-o", "BatchMode=yes"] + d.options + ["--", d.destination]
        let result = try? await SSHProcess.run(SSHProcess.tool("BRATTY_SSH_BIN", "/usr/bin/ssh", environment), arguments)
        return result?.status == 0
    }

    // MARK: - The pane's shell

    /// The `ssh` function for bash and zsh: sharing only for a session typed at a prompt on a terminal. Scripts,
    /// pipes (git, rsync) and `-O` control commands run ssh exactly as given.
    private static let shellBody = """
      case $- in *i*) ;; *) command ssh "$@"; return ;; esac
      [ -d "$BRATTY_SSH_CONTROL_DIR" ] && [ -t 0 ] && [ -t 1 ] || { command ssh "$@"; return; }
      local a
      for a in "$@"; do
        case "$a" in -O*|-[46AaCfGgKkMNnqsTtVvXxYy]O*) command ssh "$@"; return ;; esac
      done
      command ssh -o ControlMaster=auto -o "ControlPath=$BRATTY_SSH_CONTROL_DIR/%C" -o ControlPersist=no "$@"
    """

    /// zsh reads this as `$ZDOTDIR/.zshenv`: it puts the user's ZDOTDIR back (through Ghostty's integration when
    /// that would have run), reads their files as usual, then adds the function.
    private static let zshenv = """
    # Written by bratty: ssh connection sharing (Settings > General).
    if [[ -n ${BRATTY_ZSH_NEXT-} && -r ${BRATTY_ZSH_NEXT-}/.zshenv ]]; then
      'builtin' 'export' ZDOTDIR="$BRATTY_ZSH_NEXT"
    elif [[ -n ${BRATTY_ZSH_ZDOTDIR+X} ]]; then
      'builtin' 'export' ZDOTDIR="$BRATTY_ZSH_ZDOTDIR"
    else
      'builtin' 'unset' 'ZDOTDIR'
    fi
    'builtin' 'unset' 'BRATTY_ZSH_NEXT' 'BRATTY_ZSH_ZDOTDIR'
    {
      [[ ! -r ${ZDOTDIR-$HOME}/.zshenv ]] || 'builtin' 'source' '--' "${ZDOTDIR-$HOME}/.zshenv"
    } always {
      if [[ -o interactive ]] && (( ! ${+functions[ssh]} )); then
        function ssh {
    \(shellBody)
        }
      fi
    }

    """

    private static let fishScript = """
    # Written by bratty: ssh connection sharing (Settings > General).
    if status is-interactive; and not functions -q ssh
        function ssh --wraps=ssh
            if test -d "$BRATTY_SSH_CONTROL_DIR"; and isatty stdin; and isatty stdout; and not string match -qr -- '^-[46AaCfGgKkMNnqsTtVvXxYy]?O' $argv
                command ssh -o ControlMaster=auto -o "ControlPath=$BRATTY_SSH_CONTROL_DIR/%C" -o ControlPersist=no $argv
            else
                command ssh $argv
            end
        end
    end

    """

    /// `env` (a new pane's variables) plus what makes `ssh` in that pane share its connection: the control dir,
    /// an exported function for bash, a ZDOTDIR for zsh and an XDG_DATA_DIRS entry for fish. A function, not a
    /// PATH shim: a login shell's path_helper puts /usr/bin back in front. These variables are applied after
    /// Ghostty's shell integration set its own, so both chain to it.
    static func paneEnvironment(_ env: [String: String], paths: BrattyPaths, enabled: Bool,
                                inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        guard enabled, let dir = paths.sshControlDirectory() else { return env }
        var out = env
        out["BRATTY_SSH_CONTROL_DIR"] = dir
        out["BASH_FUNC_ssh%%"] = "() {\n\(shellBody)\n}"
        let shellDir = dir + "/bratty-shell"
        guard write(zshenv, to: shellDir + "/zsh/.zshenv"),
              write(fishScript, to: shellDir + "/fish/vendor_conf.d/bratty-ssh.fish") else { return out }

        let integration = BrattyConfig.value(of: "shell-integration")
        var shell = integration ?? ""
        if !["zsh", "bash", "fish", "elvish", "nushell"].contains(shell) {
            let login = getpwuid(getuid()).flatMap { $0.pointee.pw_shell.map { String(cString: $0) } }
            let command = BrattyConfig.value(of: "command") ?? inherited["SHELL"] ?? login ?? "/bin/zsh"
            shell = ((command.split(separator: " ").first.map(String.init) ?? "") as NSString).lastPathComponent
        }
        let resources = inherited["GHOSTTY_RESOURCES_DIR"] ?? Bundle.main.resourceURL?.appendingPathComponent("ghostty").path
        let ghostty = integration == "none" ? nil : resources.map { $0 + "/shell-integration" }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
        func current(_ name: String) -> String? { env[name] ?? inherited[name] }

        var zdotdir = current("ZDOTDIR")
        // Bratty started from an Bratty pane: its ZDOTDIR is ours, not the user's.
        if zdotdir?.hasSuffix("/bratty-shell/zsh") == true { zdotdir = current("BRATTY_ZSH_ZDOTDIR") }
        out["ZDOTDIR"] = shellDir + "/zsh"
        if let zdotdir { out["BRATTY_ZSH_ZDOTDIR"] = zdotdir }
        if shell == "zsh", let ghostty, exists(ghostty + "/zsh/.zshenv") {
            out["BRATTY_ZSH_NEXT"] = ghostty + "/zsh"
            if let zdotdir { out["GHOSTTY_ZSH_ZDOTDIR"] = zdotdir }
        }

        var data = [shellDir]
        if ["fish", "elvish", "nushell"].contains(shell), let ghostty, exists(ghostty) { data.append(ghostty) }
        data += (current("XDG_DATA_DIRS") ?? "/usr/local/share:/usr/share").split(separator: ":").map(String.init)
            .filter { !$0.hasSuffix("/bratty-shell") && !data.contains($0) }
        out["XDG_DATA_DIRS"] = data.joined(separator: ":")
        return out
    }

    private static func write(_ text: String, to path: String) -> Bool {
        if (try? String(contentsOfFile: path, encoding: .utf8)) == text { return true }
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil
    }
}

/// One run of `ssh` / `sftp`: an argv array (no shell), input and output through private files (a child that
/// keeps a pipe open cannot hang the caller), terminated when the task is cancelled.
enum SSHProcess {
    struct Output {
        var status: Int32
        var out: String
        var err: String
    }

    /// `BRATTY_SSH_BIN` / `BRATTY_SFTP_BIN` (tests), else the system tool.
    static func tool(_ variable: String, _ fallback: String, _ environment: [String: String]?) -> String {
        let value = environment.map { $0[variable] } ?? getenv(variable).map { String(cString: $0) }
        return value.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
    }

    private final class Running: @unchecked Sendable {
        let process = Process()
        private let lock = NSLock()
        private var started = false
        private var stopped = false
        var cancelled: Bool { lock.withLock { stopped } }

        func start() throws {
            try lock.withLock {
                if stopped { throw RemoteFSError.cancelled }
                try process.run()
                started = true
            }
        }
        func cancel() {
            lock.withLock {
                stopped = true
                guard started, process.isRunning else { return }
                process.terminate()
                let process = self.process
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
    }

    static func run(_ tool: String, _ arguments: [String], input: String = "") async throws -> Output {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("bratty-ssh-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let inURL = dir.appendingPathComponent("in"), outURL = dir.appendingPathComponent("out"), errURL = dir.appendingPathComponent("err")
        guard fm.createFile(atPath: inURL.path, contents: Data(input.utf8)), fm.createFile(atPath: outURL.path, contents: nil),
              fm.createFile(atPath: errURL.path, contents: nil),
              let inHandle = try? FileHandle(forReadingFrom: inURL), let outHandle = try? FileHandle(forWritingTo: outURL),
              let errHandle = try? FileHandle(forWritingTo: errURL)
        else { throw RemoteFSError.failed("Could not create a temporary file.") }
        defer { try? inHandle.close(); try? outHandle.close(); try? errHandle.close() }

        let running = Running()
        let process = running.process
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = inHandle
        process.standardOutput = outHandle
        process.standardError = errHandle
        // An app opened from the Finder has no locale: sftp would print non-ASCII names as \ooo. Dates stay English.
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = nil
        env["LC_CTYPE"] = "en_US.UTF-8"
        env["LC_TIME"] = "C"
        process.environment = env

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do { try running.start() } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error as? RemoteFSError ?? RemoteFSError.failed(error.localizedDescription))
                }
            }
        } onCancel: { running.cancel() }
        if running.cancelled { throw RemoteFSError.cancelled }
        func text(_ url: URL) -> String { String(decoding: (try? Data(contentsOf: url)) ?? Data(), as: UTF8.self) }
        return Output(status: status, out: text(outURL), err: text(errURL))
    }
}

/// `RemoteFileSystem` over the system `sftp` in batch mode: one short process per operation, riding the pane's
/// shared connection. BatchMode never prompts, so without that connection only keys or an agent get in.
public final class SFTPFileSystem: RemoteFileSystem {
    public let destination: SSHDestination
    private let controlDirectory: String?
    private let tool: String

    public init(destination: SSHDestination, controlDirectory: String? = BrattyPaths().sshControlDirectory(),
                environment: [String: String]? = nil) {
        self.destination = destination
        self.controlDirectory = controlDirectory
        tool = SSHProcess.tool("BRATTY_SFTP_BIN", "/usr/bin/sftp", environment)
    }

    public var displayName: String { destination.displayName }

    public func home() async throws -> String {
        let out = try await batch(["pwd"])
        let prefix = "Remote working directory: "
        guard let line = out.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix(prefix) })
        else { throw RemoteFSError.failed("sftp did not report the login directory.") }
        return String(line.dropFirst(prefix.count))
    }

    public func list(_ path: String) async throws -> [RemoteEntry] {
        Self.parseListing(try await batch(["cd " + Self.quote(path), "ls -lan"]))
    }

    /// Downloads beside `localURL` and renames into place, so a failed or cancelled transfer leaves no half file.
    public func download(_ remotePath: String, to localURL: URL) async throws {
        try await get("get", remotePath, to: localURL)
    }

    /// sftp skips links inside the folder.
    public func downloadFolder(_ remotePath: String, to localURL: URL) async throws {
        try await get("get -r", remotePath, to: localURL)
    }

    private func get(_ command: String, _ remotePath: String, to localURL: URL) async throws {
        let remote = try Self.quote(remotePath)
        let part = localURL.deletingLastPathComponent().appendingPathComponent(".bratty-part-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: part) }
        _ = try await batch(["\(command) \(remote) \(Self.quote(part.path))"])
        guard Darwin.rename(part.path, localURL.path) == 0 else {
            throw RemoteFSError.failed("Could not save \(localURL.lastPathComponent): \(String(cString: strerror(errno)))")
        }
    }

    public func put(_ localURL: URL, toPath path: String) async throws {
        try Self.validate(name: (path as NSString).lastPathComponent)
        _ = try await batch(["put \(Self.quote(localURL.path)) \(Self.quote(path))"])
    }

    public func renameNew(_ path: String, to newPath: String) async throws {
        try Self.validate(name: (newPath as NSString).lastPathComponent)
        // -l: the plain SFTP rename, which fails on an existing target; without it sftp replaces the target.
        _ = try await batch(["rename -l \(Self.quote(path)) \(Self.quote(newPath))"])
    }

    public func setPermissions(_ permissions: String, of path: String) async throws {
        let mode = permissions.dropFirst().prefix(9).reduce(0) { $0 << 1 | ("-ST".contains($1) ? 0 : 1) }
        _ = try await batch(["chmod \(String(mode, radix: 8)) \(Self.quote(path))"])
    }

    public func makeDirectory(_ path: String) async throws {
        try Self.validate(name: (path as NSString).lastPathComponent)
        _ = try await batch(["mkdir " + Self.quote(path)])
    }

    public func rename(_ path: String, to newPath: String) async throws {
        try Self.validate(name: (newPath as NSString).lastPathComponent)
        _ = try await batch(["rename \(Self.quote(path)) \(Self.quote(newPath))"])
    }

    public func remove(_ entry: RemoteEntry, in directory: String) async throws {
        try Self.validate(name: entry.name)
        let path = try Self.quote(Self.join(directory, entry.name))
        _ = try await batch([(entry.isDirectory ? "rmdir " : "rm ") + path])
    }

    /// One sftp run for all of them.
    public func removeFiles(_ entries: [RemoteEntry], in directory: String) async throws {
        for entry in entries { try Self.validate(name: entry.name) }
        guard !entries.isEmpty else { return }
        _ = try await batch(try entries.map { "rm " + (try Self.quote(Self.join(directory, $0.name))) })
    }

    // MARK: - sftp

    private func batch(_ commands: [String]) async throws -> String {
        // sftp reads lines into 2048 bytes and runs what is over as the next command.
        guard commands.allSatisfy({ $0.utf8.count <= 2046 }) else { throw RemoteFSError.failed("The path is too long for sftp.") }
        var arguments = ["-b", "-", "-o", "ControlMaster=no"]
        if let controlDirectory { arguments += ["-o", "ControlPath=\(controlDirectory)/%C"] }
        // LogLevel: a server's login banner must not pass for the error message.
        arguments += ["-o", "BatchMode=yes", "-o", "LogLevel=ERROR"] + destination.sftpOptions + [destination.sftpDestination]
        let result = try await SSHProcess.run(tool, arguments, input: commands.map { $0 + "\n" }.joined())
        guard result.status != 0 else { return result.out }
        throw Self.error(status: result.status, stderr: result.err, host: displayName)
    }

    static func error(status: Int32, stderr: String, host: String) -> RemoteFSError {
        let lines = stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Warning:") }
        let first = lines.first { !$0.hasPrefix("Connection closed") } ?? lines.first ?? "sftp exited with status \(status)"
        let noLogin = ["Permission denied (", "Host key verification failed", "Could not resolve hostname",
                       "Connection refused", "Operation timed out", "Connection timed out", "No route to host"]
        // 255 is ssh's own failure (no connection); a failed sftp command exits 1.
        if status == 255 || lines.contains(where: { line in noLogin.contains { line.contains($0) } }) {
            return .notConnected("No shared SSH connection to \(host). Open the ssh session in a new Bratty pane with "
                + "connection sharing on (Settings > General). (\(first))")
        }
        return .failed(first)
    }

    // MARK: - Names and paths

    private static func hasControlCharacter(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// A single new or existing file name.
    static func validate(name: String) throws {
        if name.isEmpty || name == "." || name == ".." || name.contains("/") || hasControlCharacter(name) {
            throw RemoteFSError.invalidName(name)
        }
    }

    /// A path as one word of an sftp batch line (sftp itself keeps quoted `*?[` literal).
    static func quote(_ path: String) throws -> String {
        if path.isEmpty || hasControlCharacter(path) { throw RemoteFSError.invalidName(path) }
        let p = path.hasPrefix("-") ? "./" + path : path
        return "\"" + p.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func join(_ directory: String, _ name: String) -> String {
        directory.hasSuffix("/") ? directory + name : directory + "/" + name
    }

    // MARK: - Listing

    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// `ls -ln` lines: type and permissions, links, uid, gid, size, month, day, time or year, name.
    /// Directories first, then by name ignoring case; `.` and `..` dropped.
    static func parseListing(_ text: String, now: Date = Date()) -> [RemoteEntry] {
        let calendar = Calendar(identifier: .gregorian)
        var entries: [RemoteEntry] = []
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("sftp> ") {
            var rest = line
            var fields: [Substring] = []
            while fields.count < 8 {
                rest = rest.drop { $0 == " " }
                let field = rest.prefix { $0 != " " }
                if field.isEmpty { break }
                fields.append(field)
                rest = rest.dropFirst(field.count)
            }
            guard fields.count == 8, fields[0].count >= 10, let type = fields[0].first, "-dlbcps".contains(type),
                  let size = Int64(fields[4]) else { continue }
            var name = String(rest.dropFirst())
            if type == "l", let arrow = name.range(of: " -> ") { name = String(name[..<arrow.lowerBound]) }
            // Some servers list `/dir/name`.
            if name.contains("/") { name = (name as NSString).lastPathComponent }
            guard !name.isEmpty, name != ".", name != ".." else { continue }

            var modified: Date?
            if let month = months.firstIndex(of: String(fields[5])), let day = Int(fields[6]) {
                var parts = DateComponents(month: month + 1, day: day)
                let time = fields[7].split(separator: ":").compactMap { Int($0) }
                if time.count == 2 {  // the last six months: no year
                    parts.year = calendar.component(.year, from: now)
                    parts.hour = time[0]
                    parts.minute = time[1]
                    modified = calendar.date(from: parts)
                    if let d = modified, d > now.addingTimeInterval(86400) {
                        parts.year! -= 1
                        modified = calendar.date(from: parts)
                    }
                } else if let year = Int(fields[7]) {
                    parts.year = year
                    modified = calendar.date(from: parts)
                }
            }
            entries.append(RemoteEntry(name: name, isDirectory: type == "d", isSymlink: type == "l", size: size,
                                       modified: modified, permissions: String(fields[0].prefix(10))))
        }
        return entries.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            let order = $0.name.caseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.name < $1.name : order == .orderedAscending
        }
    }
}
