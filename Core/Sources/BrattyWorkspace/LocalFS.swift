import Darwin
import Foundation

/// The remote file protocol for a folder on this Mac. A symlink is listed, renamed, trashed and
/// removed as the link itself; removing never reaches through a linked folder to outside `root`.
public final class LocalFS: RemoteFileSystem {
    private let root: String
    private let trashItem: @Sendable (URL) throws -> Void

    public init(root: URL, trash: (@Sendable (URL) throws -> Void)? = nil) {
        self.root = root.standardizedFileURL.path
        trashItem = trash ?? { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    }

    public var displayName: String { (root as NSString).lastPathComponent }
    public func home() async throws -> String { root }

    public func list(_ path: String) async throws -> [RemoteEntry] {
        guard let dir = opendir(path) else { throw Self.posix(path) }
        defer { closedir(dir) }
        var out: [RemoteEntry] = []
        while let item = readdir(dir) {
            let name = withUnsafeBytes(of: item.pointee.d_name) {
                String(decoding: $0.prefix(Int(item.pointee.d_namlen)), as: UTF8.self)
            }
            if name == "." || name == ".." { continue }
            var st = stat()
            guard fstatat(dirfd(dir), name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let type = st.st_mode & S_IFMT
            out.append(RemoteEntry(name: name, isDirectory: type == S_IFDIR, isSymlink: type == S_IFLNK,
                                   size: st.st_size,
                                   modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)),
                                   permissions: Self.permissions(st.st_mode)))
        }
        return out
    }

    public func download(_ remotePath: String, to localURL: URL) async throws {
        var st = stat()
        guard lstat(localURL.path, &st) == 0 else {
            return try FileManager.default.copyItem(at: URL(fileURLWithPath: remotePath), to: localURL)
        }
        // The editor hands over an empty private file: the copy replaces it and is never more readable.
        let temporary = localURL.deletingLastPathComponent().path + "/.bratty-get-\(UUID().uuidString)"
        let file = open(temporary, O_WRONLY | O_CREAT | O_EXCL, st.st_mode & 0o777)
        guard file >= 0 else { throw Self.posix(localURL.path) }
        defer { close(file) }
        do {
            let source = open(remotePath, O_RDONLY)
            guard source >= 0 else { throw Self.posix(remotePath) }
            defer { close(source) }
            guard fcopyfile(source, file, nil, copyfile_flags_t(COPYFILE_DATA)) == 0,
                  Darwin.rename(temporary, localURL.path) == 0 else { throw Self.posix(localURL.path) }
        } catch {
            unlink(temporary)
            throw error
        }
    }

    public func upload(_ localURL: URL, to remoteDirectory: String) async throws {
        try await copyIn(localURL, to: remoteDirectory)
    }

    public func makeDirectory(_ path: String) async throws {
        try Self.validate((path as NSString).lastPathComponent)
        guard mkdir(path, 0o755) == 0 else { throw Self.posix(path) }
    }

    public func rename(_ path: String, to newPath: String) async throws {
        try Self.validate((newPath as NSString).lastPathComponent)
        guard Darwin.rename(path, newPath) == 0 else { throw Self.posix(newPath) }
    }

    public func renameNew(_ path: String, to newPath: String) async throws {
        try Self.validate((newPath as NSString).lastPathComponent)
        guard renamex_np(path, newPath, UInt32(RENAME_EXCL)) == 0 else { throw Self.posix(newPath) }
    }

    public func put(_ localURL: URL, toPath path: String) async throws {
        let temporary = (path as NSString).deletingLastPathComponent + "/.bratty-put-\(UUID().uuidString)"
        do {
            try FileManager.default.copyItem(atPath: localURL.path, toPath: temporary)
            guard Darwin.rename(temporary, path) == 0 else { throw Self.posix(path) }
        } catch {
            unlink(temporary)
            throw error
        }
    }

    public func setPermissions(_ permissions: String, of path: String) async throws {
        let bits = Array(permissions.dropFirst())
        guard bits.count >= 9 else { throw RemoteFSError.failed("Bad permissions.") }
        var mode: mode_t = 0
        for (i, c) in bits.prefix(9).enumerated() where c != "-" && c != "S" && c != "T" { mode |= 0o400 >> mode_t(i) }
        // lchmod: never the target of a link.
        guard lchmod(path, mode) == 0 else { throw Self.posix(path) }
    }

    public func remove(_ entry: RemoteEntry, in directory: String) async throws {
        let path = try target(entry, in: directory)
        var st = stat()
        guard lstat(path, &st) == 0 else { throw Self.posix(path) }
        let status = st.st_mode & S_IFMT == S_IFDIR ? rmdir(path) : unlink(path)
        guard status == 0 else { throw Self.posix(path) }
    }

    public func trash(_ entry: RemoteEntry, in directory: String) async throws {
        try trashItem(URL(fileURLWithPath: try target(entry, in: directory), isDirectory: false))
    }

    /// Copies a file or folder into `directory` under its own name. Links inside are copied as links.
    public func copyIn(_ source: URL, to directory: String) async throws {
        let name = source.lastPathComponent
        try Self.validate(name)
        let into = Self.real(directory), from = Self.real(source.path)
        if into == from || into.hasPrefix(from + "/") {
            throw RemoteFSError.failed("A folder cannot be copied into itself.")
        }
        let target = (directory as NSString).appendingPathComponent(name)
        var st = stat()
        guard lstat(target, &st) != 0 else { throw RemoteFSError.failed("\"\(name)\" already exists.") }
        try FileManager.default.copyItem(atPath: source.path, toPath: target)
    }

    private func target(_ entry: RemoteEntry, in directory: String) throws -> String {
        try Self.validate(entry.name)
        let parent = (directory as NSString).standardizingPath
        // Lexically inside the root but really elsewhere: a linked folder leads out.
        if parent == root || parent.hasPrefix(root + "/") {
            let real = Self.real(parent), base = Self.real(root)
            guard real == base || real.hasPrefix(base + "/") else {
                throw RemoteFSError.failed("This folder is a link to somewhere else. Delete it there.")
            }
        }
        return (parent as NSString).appendingPathComponent(entry.name)
    }

    /// Only what a path component cannot be; other odd names on disk stay manageable.
    private static func validate(_ name: String) throws {
        if name.isEmpty || name == "." || name == ".." || name.contains("/") || name.utf8.contains(0) {
            throw RemoteFSError.invalidName(name)
        }
    }

    private static func real(_ path: String) -> String {
        guard let p = realpath(path, nil) else { return path }
        defer { free(p) }
        return String(cString: p)
    }

    private static func permissions(_ mode: mode_t) -> String {
        let type: Character = switch mode & S_IFMT {
        case S_IFDIR: "d"
        case S_IFLNK: "l"
        case S_IFREG: "-"
        default: "?"
        }
        let letters = Array("rwxrwxrwx")
        return String(type) + String((0..<9).map { mode & (0o400 >> mode_t($0)) != 0 ? letters[$0] : "-" })
    }

    private static func posix(_ path: String) -> RemoteFSError {
        let code = errno
        let name = (path as NSString).lastPathComponent
        return .failed("\(name): \(String(cString: strerror(code)))")
    }
}
