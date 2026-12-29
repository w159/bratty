import Foundation
@_exported import BrattyWorkspace   // RemoteEntry, RemoteFSError, RemoteFileSystem, LocalFS, TmuxStatus

extension RemoteFileSystem {
    public func upload(_ localURL: URL, to remoteDirectory: String) async throws {
        try await store(localURL, in: remoteDirectory, as: localURL.lastPathComponent, replacing: false)
    }

    /// Rename within a folder, never onto another entry. Case is ignored: the server may ignore it too.
    public func move(_ path: String, to newPath: String) async throws {
        let old = (path as NSString).lastPathComponent, new = (newPath as NSString).lastPathComponent
        let others = try await list(FilesPage.parent(newPath)).filter { $0.name != old }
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

    /// What removing `entry` takes, in order: for a folder everything in it first, `entry` itself last. A link is
    /// removed as the link, never followed. Nothing is changed.
    func removalSteps(_ entry: RemoteEntry, in directory: String) async throws -> [RemovalStep] {
        var steps: [RemovalStep] = []
        if entry.isDirectory {
            try Task.checkCancellation()
            try SFTPFileSystem.validate(name: entry.name)
            let path = FilesPage.join(directory, entry.name)
            let inside = try await list(path)
            for folder in inside where folder.isDirectory { steps += try await removalSteps(folder, in: path) }
            let files = inside.filter { !$0.isDirectory }
            if !files.isEmpty { steps.append(RemovalStep(directory: path, entries: files)) }
        }
        return steps + [RemovalStep(directory: directory, entries: [entry])]
    }

    func remove(_ step: RemovalStep) async throws {
        if let folder = step.entries.first, folder.isDirectory {
            try await remove(folder, in: step.directory)
        } else {
            try await removeFiles(step.entries, in: step.directory)
        }
    }

    /// Upload `localURL` as `name`: to a temporary file first, moved into place only when complete, so a failed or
    /// cancelled transfer leaves what was there. `replacing`: `name` is a regular file the user chose to replace.
    public func store(_ localURL: URL, in directory: String, as name: String, replacing: Bool) async throws {
        try SFTPFileSystem.validate(name: name)
        var stem = name
        while stem.utf8.count > 200 { stem.removeLast() }  // names are limited to 255 bytes
        let temporary = ".\(stem).bratty-upload-\(String(format: "%08x", UInt32.random(in: .min ... .max)))"
        let part = FilesPage.join(directory, temporary), target = FilesPage.join(directory, name)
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

/// Files and links of one directory, or one folder that is empty by its turn.
struct RemovalStep: Sendable {
    let directory: String
    let entries: [RemoteEntry]
}

extension RemoteEntry {
    var isRegularFile: Bool { !isDirectory && !isSymlink && permissions.first == "-" }
}
