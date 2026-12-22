import Foundation
import SQLite3

/// Moving from lmux, the app's earlier name: at the first start, while Bratty has no state of its
/// own, its state folder, terminal config and defaults are copied. lmux's files are only read.
/// The copy is made in a staging folder beside the state folder and renamed into place with a marker
/// file, so a failed or interrupted copy leaves nothing that looks complete. Nothing is logged.
public enum LmuxImport {
    public static let defaultsDomain = "dev.lmux.app"
    /// In Bratty's state folder: "copied" or "declined". Either way the question is closed.
    public static let markerName = "lmux-import"
    static let maxFileBytes = 200 << 20
    /// History's index and its side files: any size, all three or none.
    static let indexFiles = ["sessions.db", "sessions.db-wal", "sessions.db-shm"]

    public enum Outcome: Equatable, Sendable {
        case skipped
        /// `notCopied`: what stayed with lmux, each with its reason, to show the user.
        case copied(notCopied: [String])
        case declined
        /// The app must end without writing state, so the next start tries again.
        case quit
    }

    public enum Problem: Equatable, Sendable {
        case lmuxRunning
        case failed(String)
    }

    public enum Choice: Sendable { case tryAgain, startWithoutCopying, quit }

    private struct Running: Error {}
    private struct Failure: LocalizedError {
        var errorDescription: String?
    }

    /// `stateDir`: Bratty's. A `BRATTY_STATE_DIR` in `environment` is a test run: nothing is read.
    /// `ask`: what to do when lmux is running or the copy failed.
    public static func run(home: URL = FileManager.default.homeDirectoryForCurrentUser, stateDir: URL,
                           domain: String = defaultsDomain, defaults: UserDefaults = .standard,
                           environment: [String: String] = ProcessInfo.processInfo.environment,
                           ask: (Problem) -> Choice) -> Outcome {
        guard (environment["BRATTY_STATE_DIR"] ?? "").isEmpty else { return .skipped }
        let fm = FileManager.default
        let target = stateDir.resolvingSymlinksInPath()
        let staging = target.deletingLastPathComponent().appendingPathComponent(target.lastPathComponent + ".lmux-import")
        // Our own, left by a copy that was killed (the app holds its instance lock here).
        try? fm.removeItem(at: staging)
        guard !fm.fileExists(atPath: target.appendingPathComponent(markerName).path), hasNoState(target) else { return .skipped }
        let old = home.appendingPathComponent("Library/Application Support/lmux", isDirectory: true)
        let oldConfig = home.appendingPathComponent(".config/lmux/config")
        let values = UserDefaults.standard.persistentDomain(forName: domain) ?? [:]
        guard fm.fileExists(atPath: old.path) || fm.fileExists(atPath: oldConfig.path) || !values.isEmpty else { return .skipped }

        while true {
            var problem: Problem
            do {
                defer { try? fm.removeItem(at: staging) }
                if isRunning(old) { throw Running() }
                var notCopied: [String] = []
                try fm.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                if fm.fileExists(atPath: old.path) {
                    try copyState(from: old, to: staging, notCopied: &notCopied)
                    try moveArchivePaths(in: staging, from: old, to: stateDir)
                    try renameSettingValues(in: staging)
                }
                if isRunning(old) { throw Running() }  // (started while we copied)
                try copyConfig(oldConfig, home: home, notCopied: &notCopied)
                for (key, value) in values where defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
                try Data("copied\n".utf8).write(to: staging.appendingPathComponent(markerName))
                try moveIntoPlace(staging, target)
                return .copied(notCopied: notCopied)
            } catch is Running {
                problem = .lmuxRunning
            } catch {
                problem = .failed(error.localizedDescription)
            }
            switch ask(problem) {
            case .tryAgain: continue
            case .quit: return .quit
            case .startWithoutCopying:
                // (A marker that can't be written only means the question comes back.)
                try? fm.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try? Data("declined\n".utf8).write(to: target.appendingPathComponent(markerName))
                return .declined
            }
        }
    }

    private static func hasNoState(_ dir: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return true }
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return false }
        return names.allSatisfy { $0 == "bratty.lock" || $0 == ".DS_Store" }
    }

    /// One rename: `staging` becomes the state folder. An existing one (the app's lock and nothing
    /// else) is swapped out; its lock file moves over as the same file, so the lock stays held.
    private static func moveIntoPlace(_ staging: URL, _ target: URL) throws {
        let fm = FileManager.default
        guard hasNoState(target) else { throw Failure(errorDescription: "\(target.path) was written to during the copy.") }
        var flags: UInt32 = 0
        if fm.fileExists(atPath: target.path) {
            let lock = target.appendingPathComponent("bratty.lock")
            if fm.fileExists(atPath: lock.path) {
                try fm.linkItem(at: lock, to: staging.appendingPathComponent("bratty.lock"))
            }
            flags = UInt32(RENAME_SWAP)
        }
        guard renamex_np(staging.path, target.path, flags) == 0 else {
            throw Failure(errorDescription: "Couldn't move the copy to \(target.path): \(String(cString: strerror(errno)))")
        }
    }

    private static func realPath(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    private static func type(_ url: URL) throws -> FileAttributeType? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
    }

    private static func copyState(from old: URL, to staging: URL, notCopied: inout [String]) throws {
        let fm = FileManager.default
        guard let root = realPath(old.path) else { throw Failure(errorDescription: "Couldn't read \(old.path).") }
        let source = URL(fileURLWithPath: root, isDirectory: true)
        let names = try fm.contentsOfDirectory(atPath: root)
        let index = indexFiles.filter(names.contains)
        if try index.allSatisfy({ try type(source.appendingPathComponent($0)) == .typeRegular }) {
            for name in index {
                try fm.copyItem(at: source.appendingPathComponent(name), to: staging.appendingPathComponent(name))
            }
        } else {
            notCopied += index.map { "\($0) (History's index: not all of it is a plain file)" }
        }
        for name in names where !indexFiles.contains(name) {
            try copy(name, root: root, to: staging, notCopied: &notCopied)
        }
    }

    /// `path`: relative to lmux's folder (`root`). Folders, regular files up to `maxFileBytes` and
    /// links that stay inside the folder; never sockets, pipes or lock files.
    private static func copy(_ path: String, root: String, to staging: URL, notCopied: inout [String]) throws {
        let fm = FileManager.default
        let source = URL(fileURLWithPath: root + "/" + path), destination = staging.appendingPathComponent(path)
        let attributes = try fm.attributesOfItem(atPath: source.path)
        switch attributes[.type] as? FileAttributeType {
        case .typeDirectory?:
            try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for name in try fm.contentsOfDirectory(atPath: source.path) {
                try copy(path + "/" + name, root: root, to: staging, notCopied: &notCopied)
            }
            // Afterwards, and always writable by us: the staging folder must be removable.
            let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o700
            try fm.setAttributes([.posixPermissions: mode | 0o700], ofItemAtPath: destination.path)
        case .typeRegular?:
            guard source.pathExtension != "lock" else { return }
            guard (attributes[.size] as? NSNumber)?.intValue ?? 0 <= maxFileBytes else {
                notCopied.append("\(path) (over 200 MB)")
                return
            }
            try fm.copyItem(at: source, to: destination)
        case .typeSymbolicLink?:
            // Kept only when it ends up inside lmux's folder, and then relative, to the copy: a link
            // out of it would let deleting in Bratty reach lmux's or someone else's file.
            guard let end = realPath(source.path), end == root || end.hasPrefix(root + "/") else {
                notCopied.append("\(path) (a link out of lmux's folder, or to nothing)")
                return
            }
            let from = path.split(separator: "/").dropLast().map(String.init)
            let to = end.dropFirst(root.count).split(separator: "/").map(String.init)
            var common = 0
            while common < min(from.count, to.count), from[common] == to[common] { common += 1 }
            let relative = Array(repeating: "..", count: from.count - common) + to[common...]
            try fm.createSymbolicLink(atPath: destination.path,
                                      withDestinationPath: relative.isEmpty ? "." : relative.joined(separator: "/"))
        default:
            return
        }
    }

    /// The terminal config's content (lmux's may be a link to a dotfiles file). Never over one that
    /// is already there, and whole or not at all.
    private static func copyConfig(_ old: URL, home: URL, notCopied: inout [String]) throws {
        let fm = FileManager.default
        let config = home.appendingPathComponent(".config/bratty/config")
        guard (try? fm.attributesOfItem(atPath: old.path)) != nil,
              (try? fm.attributesOfItem(atPath: config.path)) == nil else { return }
        guard fm.fileExists(atPath: old.path) else {
            notCopied.append("~/.config/lmux/config (a link to nothing)")
            return
        }
        let data = try Data(contentsOf: old)
        try fm.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = config.appendingPathExtension("lmux-import")
        defer { try? fm.removeItem(at: part) }
        try data.write(to: part)
        try fm.moveItem(at: part, to: config)
    }

    /// "Open links in" stores the app's own name when links open in its browser tab.
    private static func renameSettingValues(in stateDir: URL) throws {
        let file = stateDir.appendingPathComponent("settings.plist")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let data = try Data(contentsOf: file)
        guard var values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              values["openLinksIn"] as? String == "lmux" else { return }
        values["openLinksIn"] = "bratty"
        try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
            .write(to: file, options: .atomic)
    }

    /// lmux holds an exclusive lock on `lmux.lock` for as long as it runs.
    private static func isRunning(_ state: URL) -> Bool {
        let fd = open(state.appendingPathComponent("lmux.lock").path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        if flock(fd, LOCK_SH | LOCK_NB) != 0 { return true }
        flock(fd, LOCK_UN)
        return false
    }

    /// History stores full paths of its archived transcripts: point them at the copies (where they
    /// will be, in `stateDir`), so that forgetting a session in Bratty never reaches lmux's.
    private static func moveArchivePaths(in staging: URL, from old: URL, to stateDir: URL) throws {
        let file = staging.appendingPathComponent("sessions.db").path
        guard FileManager.default.fileExists(atPath: file) else { return }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        func failed() -> Failure {
            Failure(errorDescription: "Couldn't update the copy of sessions.db: \(String(cString: sqlite3_errmsg(db)))")
        }
        guard sqlite3_open_v2(file, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw failed() }
        var statement: OpaquePointer?
        let found = sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE name = 'sessions'", -1, &statement, nil)
        // Not a database: History sets such a file aside itself.
        if found == SQLITE_NOTADB { return }
        guard found == SQLITE_OK else { throw failed() }
        let step = sqlite3_step(statement)
        sqlite3_finalize(statement)
        if step == SQLITE_DONE || step == SQLITE_NOTADB { return }
        guard step == SQLITE_ROW else { throw failed() }
        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }
        let to = quoted(stateDir.path + "/")
        for folder in Set([old.path, realPath(old.path) ?? old.path]) {
            let from = quoted(folder + "/")
            guard sqlite3_exec(db, "UPDATE sessions SET archive_path = \(to) || substr(archive_path, length(\(from)) + 1) "
                + "WHERE substr(archive_path, 1, length(\(from))) = \(from)", nil, nil, nil) == SQLITE_OK else { throw failed() }
        }
    }
}
