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
    /// A file, or an EMPTY directory. A non-empty directory fails; there is no recursive delete in step 1.
    func remove(_ entry: RemoteEntry, in directory: String) async throws
}

extension RemoteFileSystem {
    public func upload(_ localURL: URL, to remoteDirectory: String) async throws {
        try await store(localURL, in: remoteDirectory, as: localURL.lastPathComponent, replacing: false)
    }

    /// Rename within a folder, never onto another entry. Case is ignored: the server may ignore it too.
    public func move(_ path: String, to newPath: String) async throws {
        let old = (path as NSString).lastPathComponent, new = (newPath as NSString).lastPathComponent
        let others = try await list(RemoteFilesPanel.parent(newPath)).filter { $0.name != old }
        if let taken = others.first(where: { $0.name.caseInsensitiveCompare(new) == .orderedSame }) {
            throw RemoteFSError.failed("A file named “\(taken.name)” already exists.")
        }
        // A change of case only: the server may see the target as the file itself, which `renameNew` refuses.
        if old.caseInsensitiveCompare(new) == .orderedSame {
            try await rename(path, to: newPath)
        } else {
            try await renameNew(path, to: newPath)
        }
    }

    /// Upload `localURL` as `name`: to a temporary file first, moved into place only when complete, so a failed or
    /// cancelled transfer leaves what was there. `replacing`: `name` is a regular file the user chose to replace.
    public func store(_ localURL: URL, in directory: String, as name: String, replacing: Bool) async throws {
        try SFTPFileSystem.validate(name: name)
        var stem = name
        while stem.utf8.count > 200 { stem.removeLast() }  // names are limited to 255 bytes
        let temporary = ".\(stem).bratty-upload-\(String(format: "%08x", UInt32.random(in: .min ... .max)))"
        let part = RemoteFilesPanel.join(directory, temporary), target = RemoteFilesPanel.join(directory, name)
        do {
            try await put(localURL, toPath: part)
            try Task.checkCancellation()
            let there = try await list(directory)
            if replacing, let old = there.first(where: { $0.name == name }) {
                guard old.isRegularFile else { throw RemoteFSError.failed("“\(name)” is not a regular file: not replaced.") }
                // The new file would otherwise get the local file's mode, opening up a private remote file.
                try await setPermissions(old.permissions, of: part)
                try await rename(part, to: target)
            } else {
                if there.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                    throw RemoteFSError.failed("A file named “\(name)” appeared during the upload: not overwritten.")
                }
                try await renameNew(part, to: target)
            }
        } catch {
            let entry = RemoteEntry(name: temporary, isDirectory: false, isSymlink: false, size: 0, modified: nil, permissions: "")
            // A new task: this one may be cancelled.
            await Task.detached { try? await self.remove(entry, in: directory) }.value
            throw error
        }
    }
}

extension RemoteEntry {
    var isRegularFile: Bool { !isDirectory && !isSymlink && permissions.first == "-" }
}
