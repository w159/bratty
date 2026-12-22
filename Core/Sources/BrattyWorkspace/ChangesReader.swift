import BrattyProjects
import Darwin
import Foundation

public enum ChangeScope: Equatable, Sendable {
    case workingTree
    /// Everything since the merge base with the upstream, uncommitted work included.
    case upstream
    case commit(String)
}

public struct ChangedFile: Identifiable, Equatable, Sendable {
    public var id: String { path }
    public var path: String
    public var oldPath: String?
    public var kind: FileChange.Kind
    /// Nil: binary.
    public var added, removed: Int?
    public var isBinary: Bool
    public var staged, unstaged: Bool
}

public struct ChangeSet: Equatable, Sendable {
    public var branch, upstream: String?
    public var ahead, behind: Int
    public var commits: [RepoCommit]
    public var files: [ChangedFile]
}

public struct DiffLine: Equatable, Sendable {
    public enum Kind: Sendable { case context, added, removed, noNewline }
    public var kind: Kind
    public var old, new: Int?
    public var text: String
}

public struct DiffHunk: Equatable, Sendable {
    public var header: String
    public var lines: [DiffLine]
}

public struct FileDiff: Equatable, Sendable {
    public var path: String
    public var oldPath: String?
    public var hunks: [DiffHunk]
    public var isBinary, truncated, conflicted: Bool
}

/// `path` is always the repository's top folder.
public struct ChangesReader: Sendable {
    private let git: GitClient
    private let backups: URL
    /// The most of a staged copy that is backed up.
    var blobCap = 64 << 20

    static let diffCap = 400 * 1024
    static let lineCap = 5000
    private static let countCap = 2 << 20

    public init(git: GitClient = GitClient(), backups: URL) {
        self.git = git
        self.backups = backups
    }

    // MARK: - Reading

    public func read(_ path: String, scope: ChangeScope) async throws -> ChangeSet {
        let branch = await line(path, ["symbolic-ref", "-q", "--short", "HEAD"])
        let upstream = await line(path, ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"])
        var set = ChangeSet(branch: branch, upstream: upstream, ahead: 0, behind: 0, commits: [], files: [])
        if upstream != nil, let counts = await line(path, ["rev-list", "--left-right", "--count", "@{upstream}...HEAD"]) {
            let n = counts.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            if n.count == 2 { (set.behind, set.ahead) = (n[0], n[1]) }
        }
        let revs = try await revisions(path, scope)
        switch scope {
        case .commit: set.commits = try await commits(path, ["-n", "1", revs[1]])
        case .upstream where upstream != nil: set.commits = try await commits(path, ["-n", "500", "\(revs[0])..HEAD"])
        case .workingTree where upstream != nil: set.commits = try await commits(path, ["-n", "500", "@{upstream}..HEAD"])
        default: break
        }

        let names = try await diffText(path, ["--name-status", "-z", "-M"] + revs).split(separator: "\0").map(String.init)
        var files: [String: ChangedFile] = [:]
        var i = 0
        while i + 1 < names.count {
            let code = names[i].first
            let two = code == "R" || code == "C"
            guard i + (two ? 2 : 1) < names.count else { break }
            let file = names[i + (two ? 2 : 1)]
            let kind: FileChange.Kind = switch code {
            case "A", "C": .added
            case "D": .deleted
            case "R": .renamed
            case "U": .conflicted
            default: .modified
            }
            files[file] = ChangedFile(path: file, oldPath: code == "R" ? names[i + 1] : nil, kind: kind,
                                      added: 0, removed: 0, isBinary: false, staged: false, unstaged: false)
            i += two ? 3 : 2
        }
        // "added TAB removed TAB path", or with an empty path followed by the old and new names.
        var records = try await diffText(path, ["--numstat", "-z", "-M"] + revs)
            .split(separator: "\0", omittingEmptySubsequences: false).map(String.init).makeIterator()
        while let record = records.next() {
            let f = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard f.count == 3 else { continue }
            var file = f[2]
            if file.isEmpty {
                _ = records.next()
                file = records.next() ?? ""
            }
            files[file]?.added = Int(f[0])
            files[file]?.removed = Int(f[1])
            files[file]?.isBinary = f[0] == "-"
        }

        if case .commit = scope {} else {
            for change in try await git.changes(path) {
                var file = files[change.path] ?? ChangedFile(path: change.path, oldPath: change.oldPath, kind: change.kind,
                                                             added: 0, removed: 0, isBinary: false,
                                                             staged: false, unstaged: false)
                if change.kind == .untracked {
                    file.kind = .untracked
                    (file.added, file.isBinary) = Self.count(path + "/" + change.path)
                    file.removed = file.isBinary ? nil : 0
                }
                if change.kind == .conflicted { file.kind = .conflicted }
                if change.staged { file.staged = true } else { file.unstaged = true }
                files[change.path] = file
            }
        }
        set.files = files.values.sorted { $0.path < $1.path }
        return set
    }

    public func diff(_ path: String, file: ChangedFile, scope: ChangeScope) async throws -> FileDiff {
        var out = FileDiff(path: file.path, oldPath: file.oldPath, hunks: [], isBinary: file.isBinary,
                           truncated: false, conflicted: file.kind == .conflicted)
        let result: (text: String, cut: Bool)
        if file.kind == .untracked {
            var st = stat()
            // A nested repository is listed as a folder: nothing to show.
            guard lstat(path + "/" + file.path, &st) == 0, st.st_mode & S_IFMT != S_IFDIR else { return out }
            result = try await patch(path, ["--no-index", "--", "/dev/null", file.path], differs: 1)
        } else {
            let revs = try await revisions(path, scope)
            result = try await patch(path, ["-M"] + revs + ["--"] + [file.oldPath, file.path].compactMap { $0 })
        }
        let parsed = Self.parse(result.text)
        out.hunks = parsed.hunks
        out.isBinary = out.isBinary || parsed.isBinary
        out.truncated = result.cut || parsed.truncated
        return out
    }

    /// Hunks of a one-file unified diff; a combined (conflict) diff is not expected here.
    static func parse(_ text: String) -> (hunks: [DiffHunk], isBinary: Bool, truncated: Bool) {
        var hunks: [DiffHunk] = []
        var old = 0, new = 0, total = 0, binary = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            // Unicode scalars: "\r\n" is one Character, so String's own split would miss it.
            if raw.hasPrefix("@@ ") {
                let f = raw.split(separator: " ")
                guard f.count >= 3 else { continue }
                old = Int(f[1].dropFirst().split(separator: ",")[0]) ?? 0
                new = Int(f[2].dropFirst().split(separator: ",")[0]) ?? 0
                hunks.append(DiffHunk(header: String(raw), lines: []))
                continue
            }
            if raw.hasPrefix("diff --git ") { continue }
            if hunks.isEmpty {
                if raw.hasPrefix("Binary files ") || raw.hasPrefix("GIT binary patch") { binary = true }
                continue
            }
            let body = String(raw.dropFirst().prefix(2000))
            let line: DiffLine
            switch raw.first {
            case "+":
                line = DiffLine(kind: .added, old: nil, new: new, text: body)
                new += 1
            case "-":
                line = DiffLine(kind: .removed, old: old, new: nil, text: body)
                old += 1
            case " ":
                line = DiffLine(kind: .context, old: old, new: new, text: body)
                old += 1
                new += 1
            case "\\":
                line = DiffLine(kind: .noNewline, old: nil, new: nil, text: body)
            default:
                continue
            }
            total += 1
            if total > lineCap { return (hunks, binary, true) }
            hunks[hunks.count - 1].lines.append(line)
        }
        return (hunks, binary, false)
    }

    // MARK: - Changing

    public func stage(_ path: String, file: ChangedFile) async throws {
        try await write(path, ["--literal-pathspecs", "add", "-A", "--"] + paths(file, existingIn: path))
    }

    public func unstage(_ path: String, file: ChangedFile) async throws {
        try await write(path, ["--literal-pathspecs", "reset", "-q", "--"] + [file.oldPath, file.path].compactMap { $0 })
    }

    /// Puts one file back as HEAD has it. What was there, in the folder and in the index, is copied to
    /// a new backup folder first; that folder is returned.
    @discardableResult
    public func discard(_ path: String, file: ChangedFile) async throws -> URL {
        let names = [file.oldPath, file.path].compactMap { $0 }
        for name in names { try Self.check(name, in: path) }
        try await git.refuseFilters(path)
        let folder = backups.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))")
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        for name in names {
            var st = stat()
            if lstat(path + "/" + name, &st) == 0 {
                guard st.st_mode & S_IFMT != S_IFDIR else {
                    throw GitError(message: "\(name) is a folder; it is not discarded from here.")
                }
                let copy = folder.appendingPathComponent(name)
                try manager.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(atPath: path + "/" + name, toPath: copy.path)
            }
            // "mode hash stage TAB name". A submodule (160000) has no content of its own to keep.
            let listed = try await git.git(path, ["--literal-pathspecs", "ls-files", "-s", "-z", "--", name])
            guard listed.status == 0 else { throw GitClient.error(listed) }
            let entry = String(decoding: listed.out, as: UTF8.self).split(separator: "\0")
                .first { $0.hasSuffix(" 0\t" + name) && !$0.hasPrefix("160000") }
            if let entry {
                let staged = try await git.git(path, ["cat-file", "blob", String(entry.split(separator: " ")[1])],
                                               cap: blobCap + 1)
                guard staged.status == 0 else { throw GitClient.error(staged) }
                guard staged.out.count <= blobCap else {
                    throw GitError(message: "\(name): its staged copy is too large to back up; nothing was changed.")
                }
                let copy = folder.appendingPathComponent(".index/" + name)
                try manager.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                try staged.out.write(to: copy)
            }
        }
        for name in names {
            if try await git.git(path, ["cat-file", "-e", "HEAD:" + name]).status == 0 {
                try await write(path, ["--literal-pathspecs", "checkout", "-q", "HEAD", "--", name])
            } else {
                try await write(path, ["--literal-pathspecs", "rm", "-q", "--cached", "-f", "--ignore-unmatch", "--", name])
                // A case-only rename: the old name, just restored, is this same file.
                if names.contains(where: { $0 != name && $0.lowercased() == name.lowercased() }) { continue }
                if unlink(path + "/" + name) != 0 && errno != ENOENT {
                    throw GitError(message: "\(name): \(String(cString: strerror(errno)))")
                }
            }
        }
        return folder
    }

    /// Commits what is staged.
    public func commit(_ path: String, message: String) async throws {
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GitError(message: "Empty commit message.")
        }
        try await write(path, ["commit", "-m", message], hooks: true)
    }

    // MARK: - Git

    private func write(_ path: String, _ arguments: [String], hooks: Bool = false) async throws {
        let result = try await git.git(path, arguments, hooks: hooks, writes: true)
        guard result.status == 0 else { throw GitClient.error(result) }
    }

    /// `git add` fails on a rename's old name once it is gone from the index too.
    private func paths(_ file: ChangedFile, existingIn path: String) async throws -> [String] {
        guard let old = file.oldPath else { return [file.path] }
        let known = try await git.git(path, ["--literal-pathspecs", "ls-files", "-z", "--", old])
        return known.out.isEmpty ? [file.path] : [old, file.path]
    }

    private func line(_ path: String, _ arguments: [String]) async -> String? {
        guard let r = try? await git.git(path, arguments), r.status == 0 else { return nil }
        let text = String(decoding: r.out, as: UTF8.self).trimmingCharacters(in: .newlines)
        return text.isEmpty ? nil : text
    }

    /// The arguments `git diff` compares: one revision (against the working tree) or two.
    private func revisions(_ path: String, _ scope: ChangeScope) async throws -> [String] {
        func empty() async throws -> String {
            guard let hash = await line(path, ["hash-object", "-t", "tree", "/dev/null"]) else {
                throw GitError(message: "Not a git repository.")
            }
            return hash
        }
        let head = await line(path, ["rev-parse", "-q", "--verify", "HEAD"])
        switch scope {
        case .workingTree:
            if let head { return [head] }
            return [try await empty()]
        case .upstream:
            if let base = await line(path, ["merge-base", "@{upstream}", "HEAD"]) { return [base] }
            return try await revisions(path, .workingTree)
        case .commit(let hash):
            guard hash.count >= 4, hash.allSatisfy(\.isHexDigit),
                  let full = await line(path, ["rev-parse", "-q", "--verify", hash + "^{commit}"]) else {
                throw GitError(message: "No such commit.")
            }
            if let parent = await line(path, ["rev-parse", "-q", "--verify", full + "^1"]) { return [parent, full] }
            return [try await empty(), full]
        }
    }

    private func commits(_ path: String, _ arguments: [String]) async throws -> [RepoCommit] {
        let r = try await git.git(path, GitClient.logArguments + arguments + ["--"])
        return r.status == 0 ? GitClient.commits(fromLog: r.out) : []
    }

    private static let diffFlags = ["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--ignore-submodules=dirty"]

    private func diffText(_ path: String, _ arguments: [String]) async throws -> String {
        let r = try await git.git(path, ["--literal-pathspecs"] + Self.diffFlags + arguments + ["--"],
                                  overrides: git.config(path).overrides)
        guard r.status == 0 else { throw GitClient.error(r) }
        return String(decoding: r.out, as: UTF8.self)
    }

    private func patch(_ path: String, _ arguments: [String], differs: Int32 = 0) async throws -> (String, Bool) {
        let r = try await git.git(path, ["--literal-pathspecs"] + Self.diffFlags + arguments,
                                  overrides: git.config(path).overrides, cap: Self.diffCap)
        guard r.status == 0 || r.status == differs else { throw GitClient.error(r) }
        return (String(decoding: r.out, as: UTF8.self), r.out.count >= Self.diffCap)
    }

    /// Line count of an untracked file; a link counts as its one line of target. Very large: unknown.
    private static func count(_ file: String) -> (Int?, Bool) {
        var st = stat()
        guard lstat(file, &st) == 0 else { return (0, false) }
        if st.st_mode & S_IFMT == S_IFLNK { return (1, false) }
        guard st.st_mode & S_IFMT == S_IFREG else { return (0, false) }
        guard st.st_size <= countCap, let data = FileManager.default.contents(atPath: file) else { return (nil, true) }
        if data.prefix(8000).contains(0) { return (nil, true) }
        let newlines = data.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
        return (newlines + (data.isEmpty || data.last == 10 ? 0 : 1), false)
    }

    /// A repository-relative name whose folders are real folders inside the repository.
    private static func check(_ name: String, in path: String) throws {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." || $0.lowercased() == ".git" })
        else { throw GitError(message: "Bad file name.") }
        var at = path
        for part in parts.dropLast() {
            at += "/" + part
            var st = stat()
            if lstat(at, &st) == 0, st.st_mode & S_IFMT != S_IFDIR {
                throw GitError(message: "\(name) is reached through a link; it is not discarded from here.")
            }
        }
    }
}
