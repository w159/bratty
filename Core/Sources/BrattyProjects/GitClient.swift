import Foundation

/// Git on repositories that are not all trusted: reads run no pager, external diff, textconv,
/// fsmonitor, hook or repo-defined filter. Hooks run on commit and push only.
public struct GitClient: Sendable {
    private let environment: [String: String]
    private let executable: String

    private static let readTimeout: TimeInterval = 15
    private static let networkTimeout: TimeInterval = 120
    private static let diffCap = 200 * 1024

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        var env = environment
        for name in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_EXTERNAL_DIFF"] {
            env[name] = nil
        }
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_PAGER"] = "cat"
        env["GIT_EDITOR"] = "true"
        env["SSH_ASKPASS_REQUIRE"] = "never"
        env["LC_ALL"] = "C"
        self.environment = env
        executable = (env["PATH"] ?? "").split(separator: ":").map { "\($0)/git" }
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/git"
    }

    // MARK: - Reading

    public func status(_ path: String, root: String) async -> RepoStatus {
        let path = (path as NSString).standardizingPath
        let root = (root as NSString).standardizingPath
        let parent = (path as NSString).deletingLastPathComponent
        var s = RepoStatus(path: path, name: (path as NSString).lastPathComponent,
                           group: parent.hasPrefix(root + "/") ? String(parent.dropFirst(root.count + 1)) : "")
        do {
            let config = try await config(path)
            let text = try await read(path, Self.statusArguments(untracked: "normal") + ["--branch", "--show-stash"],
                                      overrides: config.overrides)
            Self.parse(status: text, into: &s)
            s.lastCommit = (try? await log(path, limit: 1))?.first
            if let url = config.remote {
                s.remoteURL = RemoteURL.strip(url)
                s.webURL = RemoteURL.web(url)
            }
            s.lastFetched = Self.lastFetched(path)
        } catch {
            s.error = error.localizedDescription
        }
        return s
    }

    public func statuses(_ paths: [(path: String, root: String)], onEach: @Sendable (RepoStatus) -> Void) async {
        await withTaskGroup(of: RepoStatus.self) { group in
            var next = paths.makeIterator()
            func add() {
                guard let (path, root) = next.next() else { return }
                group.addTask { await status(path, root: root) }
            }
            for _ in 0..<8 { add() }
            for await result in group {
                onEach(result)
                add()
            }
        }
    }

    public func changes(_ path: String) async throws -> [FileChange] {
        try await changes(path, overrides: config(path).overrides)
    }

    private func changes(_ path: String, overrides: [Override]) async throws -> [FileChange] {
        let text = try await read(path, Self.statusArguments(untracked: "all"), overrides: overrides)
        var out: [FileChange] = []
        var records = text.split(separator: "\0").makeIterator()
        func kind(_ c: Character) -> FileChange.Kind {
            switch c {
            case "A", "C": .added
            case "D": .deleted
            case "R": .renamed
            default: .modified
            }
        }
        while let record = records.next() {
            switch record.first {
            case "1", "2":
                let renamed = record.first == "2"
                let f = record.split(separator: " ", maxSplits: renamed ? 9 : 8, omittingEmptySubsequences: false)
                guard f.count == (renamed ? 10 : 9), f[1].count == 2 else { continue }
                let file = String(f[f.count - 1])
                let old = renamed ? records.next().map(String.init) : nil
                let x = f[1].first!, y = f[1].last!
                if x != "." { out.append(FileChange(path: file, kind: kind(x), staged: true, oldPath: x == "R" ? old : nil)) }
                if y != "." { out.append(FileChange(path: file, kind: kind(y), staged: false, oldPath: y == "R" ? old : nil)) }
            case "u":
                let f = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                if f.count == 11 { out.append(FileChange(path: String(f[10]), kind: .conflicted, staged: false)) }
            case "?":
                out.append(FileChange(path: String(record.dropFirst(2)), kind: .untracked, staged: false))
            default:
                continue
            }
        }
        return out
    }

    public func log(_ path: String, limit: Int) async throws -> [RepoCommit] {
        let result = try await git(path, Self.logArguments + ["-n", "\(max(0, limit))", "--"])
        if result.status != 0 {
            // A repository without commits has an empty log, not an error.
            if try await git(path, ["rev-parse", "-q", "--verify", "HEAD"]).status == 1 { return [] }
            throw Self.error(result)
        }
        return Self.commits(fromLog: result.out)
    }

    package static let logArguments = ["log", "-z", "--no-show-signature", "--format=%H%x00%s%x00%an%x00%ct"]

    /// What `logArguments` printed.
    package static func commits(fromLog data: Data) -> [RepoCommit] {
        let f = String(decoding: data, as: UTF8.self)
            .split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        return stride(from: 0, to: f.count - 3, by: 4).map {
            RepoCommit(hash: f[$0], subject: f[$0 + 1], author: f[$0 + 2],
                       date: Date(timeIntervalSince1970: TimeInterval(f[$0 + 3]) ?? 0))
        }
    }

    public func diff(_ path: String, file: FileChange) async throws -> String {
        var args = ["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--ignore-submodules=dirty"]
        if file.kind == .untracked {
            args += ["--no-index", "--", "/dev/null", file.path]
        } else {
            if file.staged { args.append("--cached") }
            args += ["--"] + [file.oldPath, file.path].compactMap { $0 }
        }
        let result = try await git(path, args, overrides: config(path).overrides, cap: Self.diffCap)
        // --no-index exits 1 when the files differ.
        guard result.status == 0 || (file.kind == .untracked && result.status == 1) else { throw Self.error(result) }
        return String(decoding: result.out, as: UTF8.self)
    }

    public func branches(_ path: String) async throws -> [String] {
        try await read(path, ["for-each-ref", "--format=%(refname:short)", "refs/heads"])
            .split(separator: "\n").map(String.init)
    }

    // MARK: - Changing

    public func fetch(_ path: String) async throws {
        try await write(path, ["fetch", "--no-recurse-submodules"], network: true)
    }

    public func pull(_ path: String) async throws {
        try await refuseFilters(path)
        try await write(path, ["pull", "--ff-only", "--no-rebase", "--no-recurse-submodules"], network: true)
    }

    /// An explicit refspec without "+", so configured push refspecs cannot turn this into a force.
    public func push(_ path: String) async throws {
        guard let branch = try await git(path, ["symbolic-ref", "-q", "--short", "HEAD"]).line else {
            throw GitError(message: "Not on a branch, nothing to push.")
        }
        let remote = try await git(path, ["config", "--get", "branch.\(branch).remote"]).line
        let merge = try await git(path, ["config", "--get", "branch.\(branch).merge"]).line
        let target = remote ?? "origin"
        guard !target.hasPrefix("-") else { throw GitError(message: "Bad remote name.") }
        var args = ["-c", "remote.\(target).mirror=false", "push"]
        if remote == nil || merge == nil { args.append("-u") }
        args += ["--", target, "refs/heads/\(branch):\(merge ?? "refs/heads/\(branch)")"]
        try await write(path, args, hooks: true, network: true)
    }

    /// Commits these files as they are in the working tree; whatever else is staged stays staged.
    public func commit(_ path: String, files: [FileChange], message: String) async throws {
        guard !files.isEmpty else { throw GitError(message: "No files chosen.") }
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GitError(message: "Empty commit message.")
        }
        let unstaged = files.filter { !$0.staged }.map(\.path)
        // `commit --only` takes the working tree, so an edit nobody chose would go in with a staged row.
        let chosen = Set(unstaged)
        // The repo's filters stay on: the commit runs them anyway, and without them a file its clean
        // filter rewrote looks modified.
        let left = Set(try await changes(path, overrides: []).filter { !$0.staged && !chosen.contains($0.path) }.map(\.path))
        for file in files where file.staged {
            if let name = [file.path, file.oldPath].compactMap({ $0 }).first(where: left.contains) {
                throw GitError(message: "\(name) also has an unstaged change that is not chosen. "
                    + "Choose both of its rows, or commit it from the Changes page.")
            }
        }
        if !unstaged.isEmpty { try await write(path, ["--literal-pathspecs", "add", "-A", "--"] + unstaged) }
        let all = Set(files.flatMap { [$0.oldPath, $0.path].compactMap { $0 } })
        try await write(path, ["--literal-pathspecs", "commit", "--only", "-m", message, "--"] + all.sorted(),
                        hooks: true)
    }

    public func switchBranch(_ path: String, to branch: String) async throws {
        guard !branch.isEmpty, !branch.hasPrefix("-") else { throw GitError(message: "Bad branch name.") }
        try await refuseFilters(path)
        try await write(path, ["switch", branch])
    }

    /// For what rewrites the working tree: with the repo's filters off, a git-crypt style repo would get
    /// its stored bytes written there, and with them on its commands would run.
    package func refuseFilters(_ path: String) async throws {
        guard let key = try await config(path).overrides.first?.key else { return }
        throw GitError(message: "This repository's own git config sets \(key), a filter that runs a program. "
            + "Bratty does not discard, pull or switch branches while it is set, because files would be "
            + "written unfiltered; use git in a terminal.")
    }

    // MARK: - Running git

    /// One config setting passed to a single git run.
    package typealias Override = (key: String, value: String)

    package func git(_ path: String, _ arguments: [String], overrides: [Override] = [], hooks: Bool = false,
                     writes: Bool = false, ssh: String? = nil, cap: Int = 16 << 20) async throws -> Command.Result {
        var args = ["-c", "core.fsmonitor=false", "-c", "core.pager=cat", "-c", "log.showSignature=false",
                    "-c", "protocol.ext.allow=never"]
        if !hooks { args += ["-c", "core.hooksPath=/dev/null"] }
        var env = environment
        if let ssh { env["GIT_SSH_COMMAND"] = ssh + " -o BatchMode=yes" }
        if !writes {
            args.append("--no-optional-locks")
            env["GIT_OPTIONAL_LOCKS"] = "0"
        }
        // Not `-c`: git splits that at the first "=", which a filter's name may contain.
        var count = Int(env["GIT_CONFIG_COUNT"] ?? "") ?? 0
        for override in overrides {
            env["GIT_CONFIG_KEY_\(count)"] = override.key
            env["GIT_CONFIG_VALUE_\(count)"] = override.value
            count += 1
        }
        if !overrides.isEmpty { env["GIT_CONFIG_COUNT"] = String(count) }
        let timeout = writes ? Self.networkTimeout : Self.readTimeout
        let result = try await Command.run(executable, args + ["-C", path] + arguments,
                                           environment: env, timeout: timeout, cap: cap)
        if result.timedOut { throw GitError(message: "git did not finish within \(Int(timeout)) seconds.") }
        return result
    }

    private func read(_ path: String, _ arguments: [String], overrides: [Override] = []) async throws -> String {
        let result = try await git(path, arguments, overrides: overrides)
        guard result.status == 0 else { throw Self.error(result) }
        return String(decoding: result.out, as: UTF8.self)
    }

    private func write(_ path: String, _ arguments: [String], hooks: Bool = false, network: Bool = false) async throws {
        let ssh = network ? try await trustedSSH(path) : nil
        let result = try await git(path, arguments, hooks: hooks, writes: true, ssh: ssh)
        guard result.status == 0 else { throw Self.error(result) }
    }

    /// Refuses a repo whose own config names a program that fetch, pull or push would run. The user's
    /// global and system settings keep working; the result is their ssh command.
    private func trustedSSH(_ path: String) async throws -> String {
        let keys = #"^(credential\.(.*\.)?helper|core\.(sshcommand|gitproxy|askpass|alternaterefscommand)|"#
            + #"remote\..*\.(uploadpack|receivepack)|gpg\.(.*\.)?(program|defaultkeycommand))$"#
        let result = try await git(path, ["config", "--show-scope", "-z", "--get-regexp", keys])
        guard result.status <= 1 else { throw Self.error(result) }
        var ssh = environment["GIT_SSH_COMMAND"]
        let fromEnvironment = ssh != nil
        let f = String(decoding: result.out, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false)
        for i in stride(from: 0, to: f.count - 1, by: 2) {
            let pair = f[i + 1].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(pair[0])
            if f[i] == "local" || f[i] == "worktree" {
                throw GitError(message: "This repository's own git config sets \(key), which would run a program. "
                    + "Bratty does not fetch, pull or push while it is set; remove it from the repository's config.")
            }
            if key == "core.sshcommand" && !fromEnvironment && pair.count > 1 { ssh = String(pair[1]) }
        }
        return ssh ?? "ssh"
    }

    /// One read of the config for the remote URL and for filters the repo itself defines: those
    /// would run on status and diff, so reads switch them off. git-lfs's own commands stay.
    package func config(_ path: String) async throws -> (remote: String?, overrides: [Override]) {
        let result = try await git(path, ["config", "--show-scope", "-z", "--get-regexp", #"^(filter|remote)\."#])
        // 1 is "no such key".
        guard result.status <= 1 else { throw Self.error(result) }
        let lfs: Set = ["git-lfs clean -- %f", "git-lfs smudge -- %f", "git-lfs filter-process",
                        "git-lfs smudge --skip -- %f", "git-lfs filter-process --skip"]
        var remotes: [(name: String, url: String)] = [], filters = Set<String>()
        let f = String(decoding: result.out, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false)
        for i in stride(from: 0, to: f.count - 1, by: 2) {
            let pair = f[i + 1].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(pair[0]), value = pair.count > 1 ? String(pair[1]) : ""
            if key.hasPrefix("remote."), key.hasSuffix(".url") {
                remotes.append((String(key.dropFirst(7).dropLast(4)), value))
            } else if key.hasPrefix("filter."), f[i] == "local" || f[i] == "worktree",
                      [".clean", ".smudge", ".process"].contains(where: key.hasSuffix), !lfs.contains(value),
                      let dot = key.lastIndex(of: ".") {
                filters.insert(String(key[..<dot]))
            }
        }
        let overrides = filters.sorted().flatMap { name in
            [("clean", ""), ("smudge", ""), ("process", ""), ("required", "false")]
                .map { (key: "\(name).\($0.0)", value: $0.1) }
        }
        return ((remotes.first { $0.name == "origin" } ?? remotes.first)?.url, overrides)
    }

    /// Submodules are compared by commit only: looking inside would run git with their config.
    private static func statusArguments(untracked: String) -> [String] {
        ["status", "--porcelain=v2", "-z", "--untracked-files=\(untracked)", "--ignore-submodules=dirty"]
    }

    private static func parse(status text: String, into s: inout RepoStatus) {
        var records = text.split(separator: "\0").makeIterator()
        while let record = records.next() {
            switch record.first {
            case "#":
                let f = record.split(separator: " ").map(String.init)
                guard f.count >= 3 else { continue }
                switch f[1] {
                case "branch.head": s.branch = f[2] == "(detached)" ? nil : f[2]
                case "branch.upstream": s.upstream = f[2]
                case "branch.ab" where f.count == 4:
                    s.ahead = abs(Int(f[2]) ?? 0)
                    s.behind = abs(Int(f[3]) ?? 0)
                case "stash": s.stashes = Int(f[2]) ?? 0
                default: break
                }
            case "1", "2":
                let xy = record.dropFirst(2).prefix(2)
                if xy.first != "." { s.staged += 1 }
                if xy.last != "." { s.modified += 1 }
                // A rename's old name is its own record.
                if record.first == "2" { _ = records.next() }
            case "u": s.conflicts += 1
            case "?": s.untracked += 1
            default: break
            }
        }
    }

    /// FETCH_HEAD's mtime; a worktree may have it in its own git dir or in the common one.
    private static func lastFetched(_ path: String) -> Date? {
        var dirs = [path + "/.git"]
        if let text = try? String(contentsOfFile: path + "/.git", encoding: .utf8), text.hasPrefix("gitdir:") {
            let dir = absolute(String(text.dropFirst(7)), from: path)
            dirs = [dir]
            if let common = try? String(contentsOfFile: dir + "/commondir", encoding: .utf8) {
                dirs.append(absolute(common, from: dir))
            }
        }
        return dirs.compactMap {
            (try? FileManager.default.attributesOfItem(atPath: $0 + "/FETCH_HEAD"))?[.modificationDate] as? Date
        }.max()
    }

    private static func absolute(_ path: String, from base: String) -> String {
        let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return ((p.hasPrefix("/") ? p : base + "/" + p) as NSString).standardizingPath
    }

    package static func error(_ result: Command.Result) -> GitError {
        let text = String(decoding: result.err.isEmpty ? result.out : result.err, as: UTF8.self)
        let lines = text.split(whereSeparator: \.isNewline).suffix(6).joined(separator: "\n")
        return GitError(message: lines.isEmpty ? "git failed (exit \(result.status))." : RemoteURL.strip(lines))
    }
}

private extension Command.Result {
    /// The one line a successful command printed.
    var line: String? {
        let text = String(decoding: out, as: UTF8.self).trimmingCharacters(in: .newlines)
        return status == 0 && !text.isEmpty ? text : nil
    }
}
