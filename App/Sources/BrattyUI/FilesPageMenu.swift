import AppKit
import BrattyTokens
import BrattyWorkspace
import UniformTypeIdentifiers

private typealias T = BrattyTokens

// The Files page's menus, operations, transfers and drag and drop, and how the controller opens
// it and follows the focused pane.

/// What to do with uploads whose names are already taken, asked once per batch.
enum RemoteClashChoice { case replace, keepBoth, skip }

enum RemoteTransferKind { case upload, download, delete }

/// One upload, download or delete in the page's footer.
@MainActor
final class RemoteTransfer {
    static let rowHeight: CGFloat = 34
    let name: String
    let kind: RemoteTransferKind
    var task: Task<Void, Never>?
    var failure: String?
    var done = false
    init(name: String, kind: RemoteTransferKind) {
        self.name = name
        self.kind = kind
    }
}

/// One footer row, under a hairline.
final class TransferRow: FlippedView {
    override func draw(_ dirtyRect: NSRect) {
        T.Colors.separator.nsColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
}

/// What a context menu acts on, fixed when it opens.
@MainActor
final class RemoteMenuContext: NSObject {
    let nodes: [FileNode]
    /// The clicked folder, when it is the only target.
    let folder: FileNode?
    /// Where Upload and New Folder go.
    let directory: String?
    init(nodes: [FileNode], folder: FileNode?, directory: String?) {
        self.nodes = nodes
        self.folder = folder
        self.directory = directory
    }
}

/// A file dragged out of the panel: Finder asks for it where it was dropped.
final class RemotePromise: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    let name: String
    let start: @MainActor (URL, @escaping (Error?) -> Void) -> Void
    private let queue = OperationQueue()
    init(name: String, start: @escaping @MainActor (URL, @escaping (Error?) -> Void) -> Void) {
        self.name = name
        self.start = start
    }
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { name }
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.start(url, completionHandler) }
        }
    }
    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { queue }
}

/// A dragged remote file: the terminal reads the quoted path, Finder the promised file.
final class RemotePathPromise: NSFilePromiseProvider {
    var path = ""
    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [.string]
    }
    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == .string ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }
    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .string ? path : super.pasteboardPropertyList(forType: type)
    }
}

extension FilesPage {
    // MARK: - The "..." menu

    func moreMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let ready = directory != nil && fileSystem != nil
        @discardableResult
        func add(_ title: String, _ symbol: String, _ action: Selector?, to: NSMenu? = nil, enabled: Bool = true) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            item.image = symbol.isEmpty ? nil : NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            (to ?? menu).addItem(item)
            return item
        }
        add("Upload here...", "arrow.up.doc", #selector(headerUpload(_:)), enabled: ready)
        add("Working folder", "folder", #selector(showWorkingFolder(_:)))
        add(hidesHidden ? "Show hidden files" : "Hide hidden files", hidesHidden ? "eye" : "eye.slash", #selector(toggleHidden(_:)))
        menu.addItem(.separator())
        add("New file", "doc.badge.plus", #selector(headerNewFile(_:)), enabled: ready)
        add("New folder", "folder.badge.plus", #selector(headerNewFolder(_:)), enabled: ready)
        add("Refresh", "arrow.clockwise", #selector(menuRefresh(_:)), enabled: fileSystem != nil)
        let sortItem = add("Sort by", "arrow.up.arrow.down", nil)
        let sub = NSMenu()
        sub.autoenablesItems = false
        for (title, key) in [("Name", "name"), ("Size", "size"), ("Modified", "modified")] {
            let item = add(title, "", #selector(menuSort(_:)), to: sub)
            item.representedObject = key
            item.state = sortOrder.key == key ? .on : .off
        }
        sortItem.submenu = sub
        menu.addItem(.separator())
        add(pinned ? "Unpin folder" : "Pin folder", pinned ? "pin.slash" : "pin", #selector(togglePin(_:)))
        return menu
    }
    @objc func showMore(_ sender: Any?) {
        moreMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: moreButton.bounds.maxY + 4), in: moreButton)
    }
    @objc func headerUpload(_ sender: Any?) {
        guard let directory else { return }
        chooseFiles { [weak self] in self?.upload($0, into: directory) }
    }
    @objc func headerNewFile(_ sender: Any?) { insertDraft(in: nil, folder: false) }
    @objc func headerNewFolder(_ sender: Any?) { insertDraft(in: nil, folder: true) }
    @objc func toggleHidden(_ sender: Any?) { hidesHidden.toggle() }
    @objc func menuSort(_ sender: Any?) {
        if let key = (sender as? NSMenuItem)?.representedObject as? String { sort(by: key) }
    }

    // MARK: - Context menu

    func menuNeedsUpdate(_ menu: NSMenu) { populate(menu, clickedRow: outline.clickedRow) }

    /// The menu for a right-click on `clickedRow` (-1: empty space).
    func populate(_ menu: NSMenu, clickedRow: Int) {
        menu.removeAllItems()
        var nodes: [FileNode] = []
        if let clicked = outline.item(atRow: clickedRow) as? FileNode, clicked.kind == .entry {
            nodes = outline.selectedRowIndexes.contains(clickedRow) ? selectedNodes : [clicked]
        }
        let single = nodes.count == 1 ? nodes[0] : nil
        let folder = single?.isFolder == true ? single : nil
        let connected = directory != nil && fileSystem != nil && retryButton.isHidden
        let context = RemoteMenuContext(nodes: nodes, folder: folder,
                                        directory: folder?.path ?? single?.directory ?? directory)
        let files = !nodes.isEmpty && !nodes.contains { $0.entry.isDirectory }
        // On this Mac a folder could be copied into itself (Downloads, or one above it).
        let downloadable = isLocal ? files : !nodes.isEmpty
        let insertable = !nodes.isEmpty && !nodes.contains { Self.hasControlCharacters($0.path) }
        let edit: [(String, Selector, Bool)?] = files && single != nil ? [("Edit", #selector(menuEdit(_:)), connected)] : []
        var items: [(String, Selector, Bool)?] = edit
        items += [
            (isLocal ? "Copy to Downloads" : "Download to Downloads", #selector(menuDownload(_:)), downloadable),
            (isLocal ? "Copy To..." : "Download To...", #selector(menuDownloadTo(_:)), downloadable),
            ("Upload Files...", #selector(menuUpload(_:)), connected && nodes.count <= 1),
            nil,
            ("New File", #selector(menuNewFile(_:)), connected && nodes.count <= 1),
            ("New Folder", #selector(menuNewFolder(_:)), connected && nodes.count <= 1),
            ("Rename", #selector(menuRenameEntry(_:)), single != nil),
            (isLocal ? "Move to Trash" : "Delete", #selector(menuDelete(_:)), !nodes.isEmpty),
            nil,
            ("Copy Path", #selector(menuCopyPath(_:)), !nodes.isEmpty),
            ("Insert Path in Terminal", #selector(menuInsertPath(_:)), insertable),
        ]
        if isLocal { items.append(("Reveal in Finder", #selector(menuReveal(_:)), !nodes.isEmpty)) }
        items += [nil, ("Refresh", #selector(menuRefresh(_:)), fileSystem != nil)]
        for entry in items {
            guard let (title, action, enabled) = entry else { menu.addItem(.separator()); continue }
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            item.representedObject = context
            menu.addItem(item)
        }
    }

    private func context(_ sender: Any?) -> RemoteMenuContext? { (sender as? NSMenuItem)?.representedObject as? RemoteMenuContext }

    @objc func menuEdit(_ sender: Any?) {
        if let node = context(sender)?.nodes.first { open(node) }
    }
    @objc func menuDownload(_ sender: Any?) {
        if let c = context(sender) { download(c.nodes, to: downloadsDirectory, reveal: false) }
    }
    @objc func menuDownloadTo(_ sender: Any?) {
        guard let c = context(sender) else { return }
        chooseFolder { [weak self] in self?.download(c.nodes, to: $0, reveal: false) }
    }
    @objc func menuUpload(_ sender: Any?) {
        guard let directory = context(sender)?.directory else { return }
        chooseFiles { [weak self] in self?.upload($0, into: directory) }
    }
    @objc func menuNewFile(_ sender: Any?) { newItem(context(sender), folder: false) }
    @objc func menuNewFolder(_ sender: Any?) { newItem(context(sender), folder: true) }
    private func newItem(_ c: RemoteMenuContext?, folder isFolder: Bool) {
        guard let c else { return }
        cancelEdit()
        if let folder = c.folder {
            Task { [weak self] in
                await self?.expandAndLoad(folder)
                self?.insertDraft(in: folder, folder: isFolder)
            }
        } else if let node = c.nodes.first, node.directory != directory {
            insertDraft(in: outline.parent(forItem: node) as? FileNode, folder: isFolder)
        } else {
            insertDraft(in: nil, folder: isFolder)
        }
    }
    @objc func menuRenameEntry(_ sender: Any?) {
        if let node = context(sender)?.nodes.first { beginEditing(node) }
    }
    @objc func menuDelete(_ sender: Any?) {
        if let c = context(sender) { delete(c.nodes) }
    }
    @objc func menuCopyPath(_ sender: Any?) {
        if let c = context(sender) { copyPaths(c.nodes) }
    }
    func copyPaths(_ nodes: [FileNode]) {
        guard let pasteboard = controller?.pasteboard else { return }
        pasteboard.clearContents()
        pasteboard.setString(nodes.map(\.path).joined(separator: "\n"), forType: .string)
    }
    @objc func menuInsertPath(_ sender: Any?) {
        if let c = context(sender) { controller?.insertRemotePaths(c.nodes.map(\.path)) }
    }
    @objc func menuReveal(_ sender: Any?) {
        for node in context(sender)?.nodes ?? [] { reveal(URL(fileURLWithPath: node.path)) }
    }
    @objc func menuRefresh(_ sender: Any?) { userRefresh() }

    // MARK: - Edits

    /// The name typed for a new folder or a rename.
    func finishName(_ name: String, of node: FileNode) {
        if node.kind == .draft { removeDraft(node) }
        if node.kind == .entry && name == node.entry.name { return }
        notices = [:]
        guard Self.isValidName(name) else {
            notices[node.directory] = ["\"\(name)\" is not a valid name."]
            if node.kind == .entry {
                let row = outline.row(forItem: node)
                if row >= 0 { outline.reloadItem(node) }
            }
            showNotices()
            return
        }
        let target = Self.join(node.directory, name)
        let draft = node.kind == .draft, folder = node.entry.isDirectory, path = node.path, directory = node.directory
        edit(in: node.directory) { fs in
            if !draft {
                try await fs.move(path, to: target)
            } else if folder {
                try await fs.makeDirectory(target)
            } else {
                // An empty file, stored the way an upload is: never over an existing name.
                let empty = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-new-\(UUID().uuidString)")
                try Data().write(to: empty)
                defer { try? FileManager.default.removeItem(at: empty) }
                try await fs.store(empty, in: directory, as: name, replacing: false)
            }
        }
    }

    /// Run one change, then list again; a failure is shown in `folder`.
    private func edit(in folder: String, _ work: @escaping (any RemoteFileSystem) async throws -> Void) {
        guard let fs = fileSystem else { return }
        let login = key
        Task { [weak self] in
            var failure: String?
            do { try await work(fs) } catch { failure = FilesPage.text(error) }
            guard let self, self.key == login else { return }
            if let failure { self.notices[folder, default: []].append(failure) }
            self.reload()
        }
    }

    func delete(_ nodes: [FileNode]) {
        guard !nodes.isEmpty, let fs = fileSystem else { return }
        guard let local = fs as? LocalFS else { return deleteRemote(nodes, fs) }
        let login = key
        confirmDelete(nodes.map(\.entry.name)) { [weak self] confirmed in
            guard confirmed, let self else { return }
            self.notices = [:]
            // Deepest first: what is selected inside a folder is gone before the folder is.
            let ordered = nodes.sorted { $0.path.count > $1.path.count }.map { ($0.entry, $0.directory) }
            Task { [weak self] in
                var failures: [(String, String)] = []
                for (entry, folder) in ordered {
                    do { try await local.trash(entry, in: folder) } catch {
                        failures.append((folder, "\(entry.name): \(FilesPage.text(error))"))
                    }
                }
                guard let self, self.key == login else { return }
                for (folder, message) in failures { self.notices[folder, default: []].append(message) }
                self.reload()
            }
        }
    }

    /// One selected item of a server: where a failure is shown, and what removing it takes.
    private typealias Removal = (name: String, folder: String, steps: [RemovalStep])

    /// A server has no Trash: folders are read to the end first, so the question says how much goes, a folder
    /// that cannot be read is left alone, and only what was counted is removed.
    private func deleteRemote(_ nodes: [FileNode], _ fs: any RemoteFileSystem) {
        let login = key
        notices = [:]
        // What is selected inside a selected folder goes with it.
        let targets = nodes.filter { n in !nodes.contains { $0.entry.isDirectory && n.path.hasPrefix($0.path + "/") } }
            .map { ($0.entry, $0.directory) }
        guard targets.contains(where: { $0.0.isDirectory }) else {
            return confirmRemoval(targets.map { ($0.0.name, $0.1, [RemovalStep(directory: $0.1, entries: [$0.0])]) }, fs)
        }
        var removals: [Removal] = []
        var failure: (folder: String, text: String)?
        startTransfer(name: "Counting items to delete", kind: .delete, login: nil) {
            for (entry, folder) in targets {
                do { removals.append((entry.name, folder, try await fs.removalSteps(entry, in: folder))) } catch {
                    if !Self.isCancel(error) { failure = (folder, "\(entry.name): \(FilesPage.text(error))") }
                    throw CancellationError()  // the message goes into the list, not the footer
                }
            }
        } finished: { [weak self] error in
            guard let self, self.key == login else { return }
            if let failure {
                self.notices[failure.folder, default: []].append(failure.text)
                self.reload()
            } else if error == nil {
                self.confirmRemoval(removals, fs)
            }
        }
    }

    private func confirmRemoval(_ removals: [Removal], _ fs: any RemoteFileSystem) {
        let login = key
        let labels = removals.map { removal in
            guard removal.steps.last?.entries.first?.isDirectory == true else { return removal.name }
            let inside = removal.steps.reduce(-1) { $0 + $1.entries.count }
            return "\(removal.name) (\(inside) item\(inside == 1 ? "" : "s") inside)"
        }
        confirmDelete(labels) { [weak self] confirmed in
            guard confirmed, let self else { return }
            self.notices = [:]
            var failures: [(String, String)] = []
            let name = removals.count == 1 ? removals[0].name : "\(removals.count) items"
            self.startTransfer(name: "Deleting \(name)", kind: .delete, login: login) {
                for removal in removals {
                    var begun = false
                    do {
                        for step in removal.steps {
                            try Task.checkCancellation()
                            // One step may remove some of its files and then fail.
                            defer { begun = true }
                            try await fs.remove(step)
                        }
                    } catch {
                        let partly = begun && removal.steps.count > 1 ? " The folder may be partly deleted." : ""
                        failures.append((removal.folder, "\(removal.name): \(Self.isCancel(error) ? "Cancelled." : FilesPage.text(error))\(partly)"))
                        if Self.isCancel(error) { throw error }
                    }
                }
            } finished: { [weak self] error in
                guard let self, self.key == login else { return }
                for (folder, message) in failures { self.notices[folder, default: []].append(message) }
                if error != nil { self.reload() }  // a cancelled transfer does not list again
            }
        }
    }

    nonisolated private static func isCancel(_ error: Error) -> Bool {
        error is CancellationError || error as? RemoteFSError == .cancelled
    }

    // MARK: - Paths

    nonisolated static func hasControlCharacters(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
    /// Single-quoted for a POSIX shell or fish: quotes and backslashes go outside the quotes, as fish reads
    /// backslashes inside them.
    nonisolated static func shellQuoted(_ s: String) -> String {
        "'" + s.map { $0 == "'" ? "'\\''" : $0 == "\\" ? "'\\\\'" : String($0) }.joined() + "'"
    }

    /// `name`, else "name 2.ext", "name 3.ext", ... : the first one `taken` refuses.
    nonisolated static func uniqueName(_ name: String, taken: (String) -> Bool) -> String {
        let ns = name as NSString
        let ext = ns.pathExtension, stem = ext.isEmpty ? name : ns.deletingPathExtension
        var candidate = name, i = 1
        while taken(candidate) {
            i += 1
            candidate = ext.isEmpty ? "\(stem) \(i)" : "\(stem) \(i).\(ext)"
        }
        return candidate
    }

    // MARK: - Transfers

    func download(_ nodes: [FileNode], to folder: URL, reveal show: Bool) {
        guard let fs = fileSystem else { return }
        for node in nodes where node.kind == .entry && !(isLocal && node.entry.isDirectory) {
            // The server chose this name: it must not lead out of `folder`.
            guard Self.isValidName(node.entry.name) else {
                notices[node.directory, default: []].append("\"\(node.entry.name)\" cannot be a local file name.")
                showNotices()
                continue
            }
            let name = Self.uniqueName(node.entry.name) {
                let path = folder.appendingPathComponent($0).path
                return reservedDownloads.contains(path) || FileManager.default.fileExists(atPath: path)
            }
            // A link may lead to a folder: only the server knows.
            startDownload(fs, node.path, to: folder.appendingPathComponent(name), replacing: false,
                          folder: node.entry.isDirectory || node.entry.isSymlink) { [weak self] destination, _ in
                if show, let destination { self?.reveal(destination) }
            }
        }
    }

    /// Download into a hidden partial file, so a cancelled or failed transfer leaves nothing behind.
    func startDownload(_ fs: any RemoteFileSystem, _ remote: String, to destination: URL, replacing: Bool, folder isFolder: Bool = false,
                       finished: @escaping (URL?, Error?) -> Void) {
        reservedDownloads.insert(destination.path)
        let part = destination.deletingLastPathComponent().appendingPathComponent(".bratty-part-\(UUID().uuidString)")
        var result = destination
        startTransfer(name: destination.lastPathComponent, kind: .download, login: nil) {
            defer { try? FileManager.default.removeItem(at: part) }
            if isFolder { try await fs.downloadFolder(remote, to: part) } else { try await fs.download(remote, to: part) }
            try Task.checkCancellation()
            if replacing {
                try? FileManager.default.removeItem(at: destination)
            } else if FileManager.default.fileExists(atPath: destination.path) {
                // Something took the name meanwhile.
                let folder = destination.deletingLastPathComponent()
                result = folder.appendingPathComponent(Self.uniqueName(destination.lastPathComponent) {
                    FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
                })
            }
            try FileManager.default.moveItem(at: part, to: result)
        } finished: { [weak self] error in
            self?.reservedDownloads.remove(destination.path)
            finished(error == nil ? result : nil, error)
        }
    }

    /// Upload local files into the remote `folder`; taken names are asked about once.
    func upload(_ urls: [URL], into folder: String) {
        guard let fs = fileSystem, !urls.isEmpty else { return }
        let login = key
        notices = [:]
        var files: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                if let local = fs as? LocalFS {
                    startTransfer(name: url.lastPathComponent, kind: .upload, login: login) {
                        try await local.copyIn(url, to: folder)
                    } finished: { _ in }
                } else {
                    notices[folder, default: []].append("\"\(url.lastPathComponent)\" is a folder: only files can be uploaded for now.")
                }
            } else {
                files.append(url)
            }
        }
        showNotices()
        guard !files.isEmpty else { return }
        Task { [weak self] in
            let existing: [RemoteEntry]
            do {
                existing = try await fs.list(folder)
            } catch {
                guard let self, self.key == login else { return }
                self.notices[folder, default: []].append(FilesPage.text(error))
                self.showNotices()
                return
            }
            // Case is ignored: on such a server `Foo` is `foo`.
            func there(_ name: String) -> RemoteEntry? {
                existing.first { $0.name == name } ?? existing.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            }
            func blocked(_ name: String) -> Bool { there(name).map { !$0.isRegularFile } ?? false }
            var taken = Set(existing.map { $0.name.lowercased() })
            var seen = taken
            let clashes = files.map(\.lastPathComponent).filter { !seen.insert($0.lowercased()).inserted }
            var choices: [Bool: RemoteClashChoice] = [:]
            // Asked apart, so that Replace is never on a sheet that lists a folder or a link.
            for isBlocked in [false, true] {
                let names = clashes.filter { blocked($0) == isBlocked }.map { there($0)?.name ?? $0 }
                guard !names.isEmpty else { continue }
                guard let self else { return }
                let why = isBlocked ? "Only a regular file can be replaced, not a folder or a link." : nil
                choices[isBlocked] = await withCheckedContinuation { done in
                    self.resolveClash(names, why) { done.resume(returning: $0) }
                }
            }
            guard let self else { return }
            for file in files {
                var name = file.lastPathComponent
                var replacing = false
                if taken.contains(name.lowercased()) {
                    switch choices[blocked(name)] ?? .skip {
                    case .skip: continue
                    case .keepBoth: name = Self.uniqueName(name) { taken.contains($0.lowercased()) }
                    case .replace:
                        guard !blocked(name) else { continue }
                        name = there(name)?.name ?? name
                        replacing = true
                    }
                }
                taken.insert(name.lowercased())
                self.startUpload(fs, file, as: name, replacing: replacing, into: folder, login: login)
            }
        }
    }

    private func startUpload(_ fs: any RemoteFileSystem, _ file: URL, as name: String, replacing: Bool,
                             into folder: String, login: AnyHashable?) {
        startTransfer(name: name, kind: .upload, login: login) {
            try await fs.store(file, in: folder, as: name, replacing: replacing)
        } finished: { _ in }
    }

    /// Run `work` (three at a time: sshd limits the sessions of a shared connection) with a footer
    /// row. `login`: list again afterwards if the panel still shows it.
    private func startTransfer(name: String, kind: RemoteTransferKind, login: AnyHashable?,
                               work: @escaping @MainActor () async throws -> Void,
                               finished: @escaping @MainActor (Error?) -> Void) {
        let transfer = RemoteTransfer(name: name, kind: kind)
        transfers.append(transfer)
        updateFooter()
        transfer.task = Task { [weak self] in
            guard let self else { return }
            await self.acquireSlot()
            var failure: Error?
            do {
                try Task.checkCancellation()
                try await work()
            } catch {
                failure = error
            }
            self.releaseSlot()
            finished(failure)
            if Task.isCancelled || failure as? RemoteFSError == .cancelled || failure is CancellationError {
                self.remove(transfer)
                return
            }
            if let failure { transfer.failure = FilesPage.text(failure) } else { transfer.done = true }
            self.updateFooter()
            if let login, self.key == login { self.reload() }
            guard failure == nil else { return }
            try? await Task.sleep(for: self.transferLinger)
            self.remove(transfer)
        }
    }

    private func acquireSlot() async {
        if runningTransfers < 3 { runningTransfers += 1; return }
        await withCheckedContinuation { transferQueue.append($0) }
    }
    private func releaseSlot() {
        if transferQueue.isEmpty { runningTransfers -= 1 } else { transferQueue.removeFirst().resume() }
    }

    func remove(_ transfer: RemoteTransfer) {
        transfers.removeAll { $0 === transfer }
        updateFooter()
    }

    func cancel(_ transfer: RemoteTransfer) {
        transfer.task?.cancel()
        remove(transfer)
    }

    private func updateFooter() {
        footerRows.subviews.forEach { $0.removeFromSuperview() }
        for (i, transfer) in transfers.enumerated() {
            let row = TransferRow()
            row.identifier = NSUserInterfaceItemIdentifier("\(i)")
            let arrow = NSImageView()
            let (symbol, verb): (String, String) = switch transfer.kind {
            case .upload: ("arrow.up", "Upload")
            case .download: ("arrow.down", "Download")
            case .delete: ("trash", "Delete")
            }
            arrow.image = NSImage(systemSymbolName: symbol, accessibilityDescription: verb)
            let label = NSTextField(labelWithString: transfer.failure.map { "\(transfer.name): \($0)" } ?? transfer.name)
            label.font = .systemFont(ofSize: 11)
            label.lineBreakMode = .byTruncatingTail
            label.toolTip = label.stringValue
            label.textColor = (transfer.failure == nil ? T.Colors.textPrimary : T.Colors.stateFailed).nsColor
            row.addSubview(arrow)
            row.addSubview(label)
            arrow.contentTintColor = T.Colors.textSecondary.nsColor
            if transfer.failure == nil && !transfer.done {
                let bar = NSProgressIndicator()
                bar.style = .bar
                bar.controlSize = .small
                bar.isIndeterminate = true
                bar.startAnimation(nil)
                row.addSubview(bar)
            }
            if !transfer.done {
                let title = transfer.failure == nil ? "Cancel" : "Dismiss"
                let button = NSButton()
                button.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: title)
                button.imagePosition = .imageOnly
                button.contentTintColor = T.Colors.textSecondary.nsColor
                button.isBordered = false
                button.setAccessibilityLabel("\(title) \(transfer.name)")
                button.tag = i
                button.target = self
                button.action = #selector(transferButton(_:))
                row.addSubview(button)
            }
            footerRows.addSubview(row)
        }
        footer.isHidden = transfers.isEmpty
        needsLayout = true
    }

    func layoutTransfers() {
        let W = footer.bounds.width, h = RemoteTransfer.rowHeight
        footerRows.frame = NSRect(x: 0, y: 0, width: W, height: CGFloat(transfers.count) * h)
        for (i, row) in footerRows.subviews.enumerated() {
            row.frame = NSRect(x: 0, y: CGFloat(i) * h, width: W, height: h)
            for v in row.subviews {
                if v is NSImageView {
                    v.frame = NSRect(x: 13, y: 10, width: 14, height: 14)
                } else if v is NSProgressIndicator {
                    v.frame = NSRect(x: 37, y: 23, width: max(0, W - 72), height: 8)
                } else if v is NSButton {
                    v.frame = NSRect(x: W - 30, y: 7, width: 20, height: 20)
                } else {
                    v.frame = NSRect(x: 37, y: 8, width: max(0, W - 70), height: 16)
                }
            }
        }
    }

    @objc func transferButton(_ sender: Any?) {
        guard let tag = (sender as? NSButton)?.tag, transfers.indices.contains(tag) else { return }
        cancel(transfers[tag])
    }

    // MARK: - Drag and drop

    /// The folder files dropped on `item` go to, and the row to highlight (nil: the whole list).
    func dropTarget(_ item: Any?) -> (folder: String, row: FileNode?)? {
        guard let node = item as? FileNode, node.kind == .entry else { return directory.map { ($0, nil) } }
        if node.isFolder { return (node.path, node) }
        if let parent = outline.parent(forItem: node) as? FileNode { return (parent.path, parent) }
        return directory.map { ($0, nil) }
    }

    private func droppedFiles(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        guard (info.draggingSource as? NSView) !== outline, !droppedFiles(info).isEmpty, let target = dropTarget(item)
        else { return [] }
        outline.setDropItem(target.row, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .copy
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let files = droppedFiles(info)
        guard !files.isEmpty, let target = dropTarget(item) else { return false }
        upload(files, into: target.folder)
        return true
    }

    /// Local rows drag as files. Remote rows drag as their quoted path, and files also as a promise.
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? FileNode, node.kind == .entry, let fs = fileSystem else { return nil }
        if isLocal { return URL(fileURLWithPath: node.path) as NSURL }
        guard !Self.hasControlCharacters(node.path) else { return nil }
        let quoted = Self.shellQuoted(node.path)
        guard !node.entry.isDirectory, Self.isValidName(node.entry.name) else { return quoted as NSString }
        let remote = node.path
        let promise = RemotePromise(name: node.entry.name) { [weak self] url, done in
            guard let self else { return done(RemoteFSError.cancelled) }
            self.startDownload(fs, remote, to: url, replacing: true) { _, error in done(error) }
        }
        let type = UTType(filenameExtension: (node.entry.name as NSString).pathExtension)
        let provider = RemotePathPromise()
        provider.fileType = (type.flatMap { $0.conforms(to: .data) ? $0 : nil } ?? .data).identifier
        provider.delegate = promise
        provider.path = quoted
        provider.userInfo = promise  // the delegate is weak
        return provider
    }

    // MARK: - Sheets

    /// Every name, scrolling: nothing is deleted unseen.
    static func nameList(_ names: [String]) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 260, height: 160)
        if let text = scroll.documentView as? NSTextView {
            text.string = names.joined(separator: "\n")
            text.isEditable = false
        }
        return scroll
    }

    /// The real panels and confirmations (never shown headless).
    func installSheets() {
        chooseFiles = { [weak self] done in
            guard let window = self?.window else { return }
            let open = NSOpenPanel()
            open.canChooseDirectories = false
            open.allowsMultipleSelection = true
            open.prompt = "Upload"
            open.beginSheetModal(for: window) { if $0 == .OK { done(open.urls) } }
        }
        chooseFolder = { [weak self] done in
            guard let window = self?.window else { return }
            let open = NSOpenPanel()
            open.canChooseDirectories = true
            open.canChooseFiles = false
            open.canCreateDirectories = true
            open.prompt = "Download"
            open.beginSheetModal(for: window) { if $0 == .OK, let url = open.url { done(url) } }
        }
        confirmDelete = { [weak self] names, done in
            guard let window = self?.window else { return done(false) }
            let alert = NSAlert()
            let local = self?.isLocal == true
            let verb = local ? "Move to Trash" : "Delete"
            alert.messageText = names.count == 1 ? "\(verb): \(names[0])?" : "\(verb) \(names.count) items?"
            if names.count > 1 { alert.accessoryView = Self.nameList(names) }
            alert.informativeText = local ? "You can put it back from the Trash." : "This removes it from the server, and a folder with everything in it. You can't undo this. Cancelling later keeps only what is not deleted yet."
            alert.addButton(withTitle: verb).hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { done($0 == .alertFirstButtonReturn) }
        }
        resolveClash = { [weak self] names, noReplace, done in
            guard let window = self?.window else { return done(.skip) }
            let alert = NSAlert()
            alert.messageText = names.count == 1 ? "\"\(names[0])\" already exists." : "\(names.count) names already exist."
            let listed = names.prefix(10).joined(separator: "\n") + (names.count > 10 ? "\n..." : "")
            alert.informativeText = listed + (noReplace.map { "\n\n" + $0 } ?? "")
            var choices: [RemoteClashChoice] = [.keepBoth]
            alert.addButton(withTitle: "Keep Both")
            if noReplace == nil {
                choices.append(.replace)
                alert.addButton(withTitle: "Replace").hasDestructiveAction = true
            }
            choices.append(.skip)
            alert.addButton(withTitle: "Skip")
            alert.beginSheetModal(for: window) {
                done(choices[$0.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue])
            }
        }
    }
}

// MARK: - Controller

extension BrattyController {
    var filesPage: FilesPage? { sidePanel?.pages[.files] as? FilesPage }
    /// The sidebar is open with Files in front.
    var filesShown: Bool { sidePanelShown && sidePanel?.state.active == .files }

    @objc func menuToggleRemoteFiles(_ s: Any?) { toggleFiles() }

    /// View > Files (Opt-Cmd-F): opens the sidebar on Files, or hides it when Files is in front.
    public func toggleFiles() {
        guard model.selected?.focusedPane != nil else { return }
        let show = !filesShown
        sidebarToggledByHand(shown: show)
        setSidebar(files: show)
    }

    /// Hidden by hand: it does not open by itself for any ssh session of the workspace until that session ends.
    func sidebarToggledByHand(shown: Bool) {
        guard let ws = model.selected else { return }
        autoOpenedFiles.remove(ws.id)
        for pane in ws.terminalPanes {
            let target = filesTarget(pane)
            remoteFilesDismissed[pane.id] = shown || target.isLocal ? nil : target.key
        }
    }

    private func setSidebar(files shown: Bool) {
        guard let ws = model.selected else { return }
        var state = SidePanelState.load(defaults, workspaceID: ws.id)
        if let panel = sidePanel, panel.context?.workspaceID == ws.id { state = panel.state }
        state.shown = shown
        if shown { state.open(.files) }
        state.save(defaults, workspaceID: ws.id)
        // Reload from what was just saved.
        let hadFocus = (stageWindow.firstResponder as? NSView).map { v in sidePanel.map { v.isDescendant(of: $0) } ?? false } ?? false
        sidePanel?.stop()
        syncSidePanel()
        if !shown, hadFocus { focusCurrent() }
        remoteFilesMenuItem?.state = filesShown ? .on : .off
        stageRoot.layoutSubtreeIfNeeded()
    }

    /// Follow the focused pane: the sidebar, the Files page, and opening by itself for ssh.
    func syncRemoteFiles() {
        syncSidePanel()
        let auto = settings.remoteFilesAutoOpen
        // Nothing to decide: skip the process lookup.
        if auto || !autoOpenedFiles.isEmpty, let ws = model.selected, let pane = ws.focusedPane, pane.content == nil {
            // A session that ended takes its manual hide with it.
            if !remoteFilesDismissed.isEmpty {
                let panes = model.workspaces.flatMap(\.panes)
                for (id, key) in remoteFilesDismissed where panes.first(where: { $0.id == id }).map(filesTarget)?.key != key {
                    remoteFilesDismissed[id] = nil
                }
            }
            let target = filesTarget(pane)
            if autoOpenedFiles.contains(ws.id), target.isLocal || !auto {
                autoOpenedFiles.remove(ws.id)
                if filesShown { setSidebar(files: false) }
            } else if auto, !target.isLocal, remoteFilesDismissed[pane.id] == nil, !sidePanelShown {
                autoOpenedFiles.insert(ws.id)
                setSidebar(files: true)
            }
        }
        remoteFilesMenuItem?.state = filesShown ? .on : .off
        filesPage?.sync()
    }

    /// A title change marks a command starting or ending. The shell titles the pane just before the
    /// command's process exists, so look once now and once shortly after.
    func remoteFilesTitleChanged() {
        guard filesShown || settings.remoteFilesAutoOpen else { return }
        syncRemoteFiles()
        remoteFilesRecheck?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.syncRemoteFiles() } }
        remoteFilesRecheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// The pane's ssh login, else its folder on this Mac.
    func filesTarget(_ pane: Pane) -> RemoteFilesTarget {
        if let target = remoteFilesProvider?(pane) { return target }
        if remoteFilesProvider == nil, let destination = SSHSession.destination(foregroundPID: pane.surface.foregroundPID) {
            return RemoteFilesTarget(key: AnyHashable(destination)) { SFTPFileSystem(destination: destination) }
        }
        let directory = pane.cwd ?? NSHomeDirectory()
        return RemoteFilesTarget(key: RemoteFilesTarget.localKey, directory: directory) {
            LocalFS(root: URL(fileURLWithPath: directory, isDirectory: true))
        }
    }

    /// Open a file from the tree. `keep` false: a preview tab (slanted title) that the next preview
    /// replaces, until it is kept by a double click or an edit.
    func openFile(_ fileSystem: any RemoteFileSystem, path: String, keep: Bool) {
        func editor(_ pane: Pane) -> RemoteEditor? { pane.content as? RemoteEditor }
        let open = contentPanes.first {
            guard let e = editor($0), e.path == path else { return false }
            return (e.fileSystem is LocalFS && fileSystem is LocalFS) || e.fileSystem.displayName == fileSystem.displayName
        }
        if let open {
            if keep { editor(open)?.isPreview = false }
            focus(open)
        } else {
            let old = contentPanes.first { editor($0)?.isPreview == true && editor($0)?.hasUnsavedChanges == false }
            openRemoteFile(fileSystem, path: path)
            guard let new = model.selected?.focusedPane, let e = editor(new), e.path == path else { return }
            e.isPreview = !keep
            if let old { requestCloseTab(old) }
        }
        refreshPaneChrome()
    }

    /// Type paths, quoted, into the terminal (no Return).
    func insertRemotePaths(_ paths: [String]) {
        var pane = model.selected?.focusedPane
        if pane?.content != nil { pane = model.selected?.terminalPanes.first { $0.id == filesPage?.paneID } ?? model.selected?.terminalPanes.first }
        guard let pane, !pane.surface.inputHeld, !paths.contains(where: FilesPage.hasControlCharacters) else {
            if !headless { NSSound.beep() }
            return
        }
        let text = paths.map(FilesPage.shellQuoted).joined(separator: " ")
        log("insert remote path \(text)")
        selectTab(pane)
        pane.surface.sendText(text)
        stageWindow.makeFirstResponder(pane.focusTarget)
    }
}
