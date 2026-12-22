import Foundation

public enum AgentAction: Sendable, Equatable {
    case addStdio(name: String, command: [String])
    case addHTTP(name: String, url: String)
    case removeMCP(name: String)
    case setPlugin(name: String, enabled: Bool)
    case installPlugin(name: String)
    case uninstallPlugin(name: String)
    case updatePlugin(name: String)
}

public struct AgentCommandError: Error, Equatable, Sendable {
    public let message: String
}

/// argv arrays for the agents' own CLIs; no shell is involved.
public enum AgentCommand {
    public static func argv(_ action: AgentAction, agent: AgentID) throws -> [String] {
        // pi's sources are npm:, git:, a URL or a full path; a relative one would resolve from the home.
        if agent == .pi {
            switch action {
            case let .installPlugin(name), let .uninstallPlugin(name):
                guard name.wholeMatch(of: /[A-Za-z0-9_@\/][A-Za-z0-9_.@\/:~+=\-]*/) != nil else {
                    throw AgentCommandError(message: "Use npm:, git:, a URL or a full path; no spaces and no leading - . ~")
                }
                if case .installPlugin = action { return ["pi", "install", name] }
                return ["pi", "remove", name]
            case .updatePlugin: return ["pi", "update", "--extensions"]
            default: throw AgentCommandError(message: "pi has no command for this")
            }
        }
        // A leading "-" would be read as an option.
        func checked(_ name: String) throws -> String {
            guard name.wholeMatch(of: /[A-Za-z0-9_@][A-Za-z0-9_.@\/:\-]*/) != nil else {
                throw AgentCommandError(message: "Name may hold letters, digits and _ . @ / : - and may not start with -")
            }
            return name
        }
        let unsupported = AgentCommandError(message: "\(agent.rawValue) has no command for this")
        let scope = agent == .claude ? ["--scope", "user"] : []
        switch action {
        case let .addStdio(name, command):
            guard agent == .claude || agent == .codex else { throw unsupported }
            guard let first = command.first, !first.isEmpty else { throw AgentCommandError(message: "Command is empty") }
            return [agent.rawValue, "mcp", "add"] + scope + [try checked(name), "--"] + command
        case let .addHTTP(name, url):
            guard agent == .claude || agent == .codex else { throw unsupported }
            guard let u = URLComponents(string: url), u.scheme == "http" || u.scheme == "https", u.host?.isEmpty == false,
                  u.user == nil, u.password == nil else {
                throw AgentCommandError(message: "Use an http(s) URL without a user or password in it")
            }
            if agent == .claude {
                return ["claude", "mcp", "add"] + scope + ["--transport", "http", try checked(name), url]
            }
            return ["codex", "mcp", "add", try checked(name), "--url", url]
        case let .removeMCP(name):
            guard agent == .claude || agent == .codex else { throw unsupported }
            return [agent.rawValue, "mcp", "remove"] + scope + [try checked(name)]
        case let .setPlugin(name, enabled):
            guard agent == .claude || agent == .omp else { throw unsupported }
            return [agent.rawValue, "plugin", enabled ? "enable" : "disable"] + scope + [try checked(name)]
        case let .installPlugin(name):
            return [agent.rawValue, "plugin", agent == .codex ? "add" : "install"] + scope + [try checked(name)]
        case let .uninstallPlugin(name):
            return [agent.rawValue, "plugin", agent == .codex ? "remove" : "uninstall"] + scope + [try checked(name)]
        case let .updatePlugin(name):
            guard agent == .claude || agent == .omp else { throw unsupported }
            return [agent.rawValue, "plugin", agent == .omp ? "upgrade" : "update"] + scope + [try checked(name)]
        }
    }

    /// Splits a typed command line into words: quotes and backslash only, nothing is expanded.
    public static func words(_ line: String) throws -> [String] {
        var out: [String] = []
        var word = ""
        var started = false
        var quote: Character?
        var escaped = false
        for ch in line {
            if escaped {
                word.append(ch)
                escaped = false
            } else if ch == "\\", quote != "'" {
                escaped = true
                started = true
            } else if let q = quote {
                if ch == q { quote = nil } else { word.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch
                started = true
            } else if ch.isWhitespace {
                if started { out.append(word) }
                word = ""
                started = false
            } else {
                word.append(ch)
                started = true
            }
        }
        guard quote == nil, !escaped else { throw AgentCommandError(message: "Unfinished quote or backslash") }
        if started { out.append(word) }
        return out
    }

    /// The command as shown to the user: quoted like a shell line, secrets masked.
    public static func display(_ argv: [String]) -> String {
        var hide = false
        var previous = ""
        return argv.map { a in
            // `-u user:password` is only known as a pair.
            let pair = previous == "-u" || previous == "--user"
            previous = a
            var shown = hide ? "***" : pair ? String(AgentSecrets.mask("-u " + a).dropFirst(3)) : AgentSecrets.mask(a)
            // `--api-key VALUE`: the value is the next word.
            hide = a.wholeMatch(of: /(?i)--?[a-z\-]*(token|secret|password|passwd|key|auth)[a-z\-]*/) != nil
            if shown.isEmpty || shown.contains(where: { !($0.isLetter || $0.isNumber || "_./:@=-+,*".contains($0)) }) {
                shown = "'" + shown.replacingOccurrences(of: "'", with: "'\\''") + "'"
            }
            return shown
        }.joined(separator: " ")
    }
}

/// Best-effort masking of text that is about to be shown.
public enum AgentSecrets {
    public static func mask(_ text: String) -> String {
        // Runs around a keyword are bounded: an open-ended one takes minutes on a long line.
        var s = text
        // URL credentials and query values.
        s = s.replacing(/(:\/\/)[^\/\s"']+@/) { "\($0.1)***@" }
        s = s.replacing(/([?&][A-Za-z0-9_.\-]+=)[^&\s"']+/) { "\($0.1)***" }
        s = s.replacing(/(?i)\b((bearer|basic)\s+)[A-Za-z0-9._~+\/=\-]{8,}/) { "\($0.1)***" }
        // --token value, --password=value. The flag ends in the word, so --max-tokens and
        // --token-file stay. A variable or `$(cat ...)` there is not the secret itself.
        s = s.replacing(/(?i)(--[a-z0-9\-]{0,40}(?:token|secret|password|passwd|(?:api|access|secret|private)-?key|auth)(?:=|\s+))(?!["']?\$[\({A-Za-z_])("(?:\\.|[^"\\\r\n])+"|'[^'\r\n]+'|(?!-|\*\*\*)[^\s"']+)/) { "\($0.1)***" }
        // -u user:password, quoted or not. All-digit pairs are uid:gid.
        s = s.replacing(/((?:^|\s)(?:-u|--user)(?:\s+|=)(["'])[^\s:"']+:)(?!\$[\({A-Za-z_])(?:(?!\2)[^\r\n])+/) { "\($0.1)***" }
        s = s.replacing(/((?:^|\s)(?:-u|--user)(?:\s+|=)[^\s:"'\-][^\s:"']*:)(?!\$[\({A-Za-z_]|\d+(?:\s|$)|\*\*\*)[^\s"']+/) { "\($0.1)***" }
        s = s.replacing(/(\bsshpass\s+-p\s*)("[^"\r\n]*"|'[^'\r\n]*'|[^\s"']+)/) { "\($0.1)***" }
        s = s.replacing(/(?i)(\b(?:set-)?cookie\s*:\s*)[^"'\r\n]+/) { "\($0.1)***" }
        s = s.replacing(/(?i)(\bx-[a-z0-9\-]{0,40}(?:auth|token|key|secret|session)[a-z0-9\-]{0,40}\s*:\s*)[^\s"']+/) { "\($0.1)***" }
        s = s.replacing(/\beyJ[A-Za-z0-9_\-]{4,}\.[A-Za-z0-9_\-]{4,}\.[A-Za-z0-9_\-]*/) { _ in "***" }
        // A quoted value goes whole, spaces included.
        s = s.replacing(/(?i)((?:token|secret|password|passwd|api[_\-]?key|authorization|credential)[A-Za-z0-9_\-]{0,40}["']?\s*[=:]\s*)(["'])(?!\*\*\*|bearer\b|basic\b)(?:\\.|(?!\2)[^\\\r\n])+\2/) { "\($0.1)\($0.2)***\($0.2)" }
        // NAME_TOKEN=value, "apiKey": "value", Authorization: value
        s = s.replacing(/(?i)((token|secret|password|passwd|api[_\-]?key|authorization|credential)[A-Za-z0-9_\-]{0,40}["']?\s*[=:]\s*["']?)(?!\*\*\*|bearer\b|basic\b)[^\s"',}]+/) { "\($0.1)***" }
        // Well-known token shapes.
        s = s.replacing(/\b(sk-|ghp_|gho_|github_pat_|xox[abprs]-|AKIA|AIza)[A-Za-z0-9_\-]{8,}/) { _ in "***" }
        return s
    }
}

public enum AgentRunner {
    public struct Result: Sendable {
        /// nil when the program did not start or was stopped.
        public let status: Int32?
        /// stdout and stderr, masked.
        public let output: String
    }

    /// A GUI app's PATH lacks the places the CLIs install to.
    public static func searchPath(_ env: [String: String]) -> [String] {
        let home = env["HOME"] ?? NSHomeDirectory()
        return (env["PATH"] ?? "").split(separator: ":").map(String.init)
            + [home + "/.local/bin", home + "/.bun/bin", "/opt/homebrew/bin", "/usr/local/bin"]
    }

    /// The program's path on `searchPath`; nil when it is not installed.
    public static func find(_ name: String, _ env: [String: String]) -> String? {
        searchPath(env).map { $0 + "/" + name }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func run(_ argv: [String], environment env: [String: String] = ProcessInfo.processInfo.environment,
                           timeout: TimeInterval = 60) async -> Result {
        await withCheckedContinuation { done in
            DispatchQueue.global().async { done.resume(returning: runBlocking(argv, env, timeout)) }
        }
    }

    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ d: Data) { lock.withLock { if data.count < 200_000 { data.append(d) } } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }

    private static func runBlocking(_ argv: [String], _ env: [String: String], _ timeout: TimeInterval) -> Result {
        let dirs = searchPath(env)
        guard let name = argv.first,
              let exe = dirs.map({ $0 + "/" + name }).first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        else { return Result(status: nil, output: "\(argv.first ?? "command") was not found") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = Array(argv.dropFirst())
        var child = env
        child["PATH"] = dirs.joined(separator: ":")
        p.environment = child
        // Not the app's directory: a project's config must not be picked up.
        p.currentDirectoryURL = URL(fileURLWithPath: env["HOME"] ?? NSHomeDirectory(), isDirectory: true)
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let buffer = Buffer()
        let eof = DispatchSemaphore(value: 0)
        let exited = DispatchSemaphore(value: 0)
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty {
                h.readabilityHandler = nil
                eof.signal()
            } else {
                buffer.append(d)
            }
        }
        p.terminationHandler = { _ in exited.signal() }
        do { try p.run() }
        catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return Result(status: nil, output: "\(name) could not be started")
        }
        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(p.processIdentifier, SIGKILL)
                exited.wait()
            }
        }
        // A grandchild may keep the pipe open: don't wait for it.
        _ = eof.wait(timeout: .now() + 1)
        pipe.fileHandleForReading.readabilityHandler = nil
        let out = AgentSecrets.mask(buffer.text)
        if timedOut { return Result(status: nil, output: out + "\nStopped after \(Int(timeout)) s") }
        return Result(status: p.terminationStatus, output: out)
    }
}
