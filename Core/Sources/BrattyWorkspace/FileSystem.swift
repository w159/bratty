import Foundation

/// One entry of a remote directory listing.
public struct RemoteEntry: Equatable, Hashable, Sendable {
    public var name: String
    public var isDirectory: Bool
    public var isSymlink: Bool
    public var size: Int64
    public var modified: Date?
    public var permissions: String   // "drwxr-xr-x"
    public init(name: String, isDirectory: Bool, isSymlink: Bool, size: Int64, modified: Date?, permissions: String) {
        self.name = name; self.isDirectory = isDirectory; self.isSymlink = isSymlink
        self.size = size; self.modified = modified; self.permissions = permissions
    }
}

public enum RemoteFSError: Error, Equatable {
    case notConnected(String)      // no shared connection and no batch login; the text is for the user
    case invalidName(String)       // empty, "." / "..", contains "/" or a control character
    case failed(String)            // the tool's own message, first line
    case cancelled
}

/// Remote file operations for one ssh destination. Every call is async and safe to cancel.
public protocol RemoteFileSystem: AnyObject, Sendable {
    /// "user@host" (or the host alias) for titles.
    var displayName: String { get }
    /// The login directory, absolute.
    func home() async throws -> String
    func list(_ path: String) async throws -> [RemoteEntry]
    func download(_ remotePath: String, to localURL: URL) async throws
    /// A folder and everything in it, or whatever a link leads to, as `localURL` (which must not exist).
    func downloadFolder(_ remotePath: String, to localURL: URL) async throws
    func upload(_ localURL: URL, to remoteDirectory: String) async throws
    func makeDirectory(_ path: String) async throws
    /// Replaces whatever is at `newPath`. Callers want `move` or `store`.
    func rename(_ path: String, to newPath: String) async throws
    /// Fails when `newPath` exists.
    func renameNew(_ path: String, to newPath: String) async throws
    /// Write a local file to exactly `path`, over whatever is there. Callers want `store`.
    func put(_ localURL: URL, toPath path: String) async throws
    /// `permissions` as a listing spells them ("-rw-------").
    func setPermissions(_ permissions: String, of path: String) async throws
    /// A file, or an EMPTY directory. A non-empty directory fails: callers want `removalSteps`.
    func remove(_ entry: RemoteEntry, in directory: String) async throws
    /// Several files or links of one directory; stops at the first that fails.
    func removeFiles(_ entries: [RemoteEntry], in directory: String) async throws
}

extension RemoteFileSystem {
    public func downloadFolder(_ remotePath: String, to localURL: URL) async throws {
        try await download(remotePath, to: localURL)
    }
    public func removeFiles(_ entries: [RemoteEntry], in directory: String) async throws {
        for entry in entries { try await remove(entry, in: directory) }
    }
}
