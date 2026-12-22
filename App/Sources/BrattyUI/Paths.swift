import Foundation

/// Where Bratty keeps its state and sockets. Everything is overridable from the
/// environment so tests never touch the user's real files.
///
///   BRATTY_STATE_DIR      state dir (default ~/Library/Application Support/bratty)
///   BRATTY_BIN_DIR        dir holding `bratty` (CLI) and `bratty-hook` (default: Bratty.app/Contents/Resources/bin)
///   BRATTY_PANE_COMMAND   run this instead of the login shell in every pane (tests)
///
/// The app deliberately ignores BRATTY_SOCKET / BRATTY_PANE_ID from its own
/// environment: those belong to a parent Bratty when Bratty is launched from a pane.
public struct BrattyPaths {
    public var stateDir: URL
    public var binDir: URL?
    public var paneCommand: String?

    public init(environment env: [String: String] = ProcessInfo.processInfo.environment) {
        if let dir = env["BRATTY_STATE_DIR"], !dir.isEmpty {
            stateDir = URL(fileURLWithPath: dir)
        } else {
            stateDir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/bratty")
        }
        if let dir = env["BRATTY_BIN_DIR"], !dir.isEmpty {
            binDir = URL(fileURLWithPath: dir)
        } else {
            binDir = Bundle.main.resourceURL.map { $0.appendingPathComponent("bin") }
        }
        paneCommand = env["BRATTY_PANE_COMMAND"].flatMap { $0.isEmpty ? nil : $0 }
    }

    public var layoutFile: URL { stateDir.appendingPathComponent("layout.json") }
    /// Hook socket (BrattyHooks wire format). Same default as `HookSocket.defaultPath()`.
    public var hookSocket: String { socketDir.appendingPathComponent("bratty.sock").path }
    /// CLI control socket.
    public var controlSocket: String { socketDir.appendingPathComponent("control.sock").path }

    /// Where the sockets live: the state dir, unless its path is too long for a Unix socket
    /// (104 bytes on macOS), then a short per-user dir `/tmp/bratty-<uid>/<hash of the state dir>`
    /// (0700, must be ours), so a deep BRATTY_STATE_DIR never silently disables agent state.
    public var socketDir: URL {
        if stateDir.appendingPathComponent("control.sock").path.utf8.count < 100 { return stateDir }
        let base = Self.shortDir
        let dir = base.appendingPathComponent(stateHash, isDirectory: true)
        // Someone else's (or a symlinked) dir: fall back to the state dir (sockets fail loudly there).
        for d in [base, dir] where !Self.makePrivate(d) { return stateDir }
        return dir
    }
    /// Where shared ssh connections keep their control sockets (`ssh -o ControlPath=<dir>/%C`), 0700 and ours:
    /// `<state dir>/ssh`, else `/tmp/bratty-<uid>/ssh-<hash>` when that path is too deep (the socket, its 40-byte %C
    /// and the 17 bytes ssh appends while creating it must stay under 104) or has characters ssh would read as
    /// syntax. nil: no safe directory, so no sharing.
    public func sshControlDirectory() -> String? {
        let own = stateDir.appendingPathComponent("ssh", isDirectory: true)
        if own.path.utf8.count + 1 + 40 + 17 < 104, !own.path.contains(where: { $0.isWhitespace || "\"'\\%$#".contains($0) }) {
            try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            return Self.makePrivate(own) ? own.path : nil
        }
        let base = Self.shortDir
        let dir = base.appendingPathComponent("ssh-" + stateHash, isDirectory: true)
        for d in [base, dir] where !Self.makePrivate(d) { return nil }
        return dir.path
    }

    private static var shortDir: URL { URL(fileURLWithPath: "/tmp/bratty-\(getuid())", isDirectory: true) }
    private var stateHash: String {
        var h: UInt64 = 1469598103934665603
        for b in stateDir.standardizedFileURL.path.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return String(h, radix: 36)
    }
    /// `d` is a real directory of this user, made if missing and made 0700.
    private static func makePrivate(_ d: URL) -> Bool {
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(d.path, &st) == 0, st.st_uid == getuid(), (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        return st.st_mode & 0o077 == 0 || chmod(d.path, 0o700) == 0
    }
    /// The state dir is a directory of this user (lstat; a symlink to one is followed once), made
    /// 0700. False when it belongs to someone else: Bratty then starts nothing from it.
    public func secureStateDir() -> Bool {
        var st = stat()
        guard lstat(stateDir.path, &st) == 0, st.st_uid == getuid() else { return false }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            guard stat(stateDir.path, &st) == 0, st.st_uid == getuid() else { return false }
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        if st.st_mode & 0o077 != 0 { return chmod(stateDir.path, 0o700) == 0 }
        return true
    }
    public var hookBinary: String? { binDir.map { $0.appendingPathComponent("bratty-hook").path } }
}
