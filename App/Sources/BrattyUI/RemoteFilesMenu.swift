import AppKit
import UniformTypeIdentifiers

// The remote file panel's context menu, operations, transfers and drag and drop, and how the
// controller shows it and points it at the focused pane.

/// What to do with uploads whose names are already taken, asked once per batch.
enum RemoteClashChoice { case replace, keepBoth, skip }

/// One upload or download in the panel's footer.
@MainActor
final class RemoteTransfer {
    static let rowHeight: CGFloat = 30
    let name: String
    let isUpload: Bool
    var task: Task<Void, Never>?
    var failure: String?
    var done = false
    init(name: String, isUpload: Bool) {
        self.name = name
        self.isUpload = isUpload
    }
}

/// What a context menu acts on, fixed when it opens.
@MainActor
final class RemoteMenuContext: NSObject {
    let nodes: [RemoteNode]
    /// The clicked folder, when it is the only target.
    let folder: RemoteNode?
    /// Where Upload and New Folder go.
    let directory: String?
    init(nodes: [RemoteNode], folder: RemoteNode?, directory: String?) {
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

extension RemoteFilesPanel {
    // MARK: - Context menu

    func menuNeedsUpdate(_ menu: NSMenu) { populate(menu, clickedRow: outline.clickedRow) }

    /// The menu for a right-click on `clickedRow` (-1: empty space).
    func populate(_ menu: NSMenu, clickedRow: Int) {
        menu.removeAllItems()
        var nodes: [RemoteNode] = []
        if let clicked = outline.item(atRow: clickedRow) as? RemoteNode, clicked.kind == .entry {
            nodes = outline.selectedRowIndexes.contains(clickedRow) ? selectedNodes : [clicked]
        }
        let single = nodes.count == 1 ? nodes[0] : nil
        let folder = single?.isFolder == true ? single : nil
        let connected = directory != nil && fileSystem != nil && !scroll.isHidden
        let context = RemoteMenuContext(nodes: nodes, folder: folder,
                                        directory: folder?.path ?? single?.directory ?? directory)
        let files = !nodes.isEmpty && !nodes.contains { $0.entry.isDirectory }
        let insertable = !nodes.isEmpty && !nodes.contains { Self.hasControlCharacters($0.path) }
        let edit: [(String, Selector, Bool)?] = files && single != nil ? [("Edit", #selector(menuEdit(_:)), connected)] : []
        let items: [(String, Selector, Bool)?] = edit + [
            ("Download to Downloads", #selector(menuDownload(_:)), files),
            ("Download To…", #selector(menuDownloadTo(_:)), files),
            ("Upload Files…", #selector(menuUpload(_:)), connected && nodes.count <= 1),
            nil,
            ("New Folder", #selector(menuNewFolder(_:)), connected && nodes.count <= 1),
            ("Rename", #selector(menuRenameEntry(_:)), single != nil),
            ("Delete", #selector(menuDelete(_:)), !nodes.isEmpty),
            nil,
            ("Copy Path", #selector(menuCopyPath(_:)), !nodes.isEmpty),
            ("Insert Path in Terminal", #selector(menuInsertPath(_:)), insertable),
            nil,
            ("Refresh", #selector(menuRefresh(_:)), fileSystem != nil),
        ]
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
    @objc func menuNewFolder(_ sender: Any?) {
        guard let c = context(sender) else { return }
        cancelEdit()
        if let folder = c.folder {
            Task { [weak self] in
                await self?.expandAndLoad(folder)
                self?.insertDraft(in: folder)
            }
        } else if let node = c.nodes.first, node.directory != directory {
            insertDraft(in: outline.parent(forItem: node) as? RemoteNode)
        } else {
            insertDraft(in: nil)
        }
    }
    @objc func menuRenameEntry(_ sender: Any?) {
        if let node = context(sender)?.nodes.first { beginEditing(node) }
    }
    @objc func menuDelete(_ sender: Any?) {
        if let c = context(sender) { delete(c.nodes) }
    }
    @objc func menuCopyPath(_ sender: Any?) {
        guard let c = context(sender), let pasteboard = controller?.pasteboard else { return }
        pasteboard.clearContents()
        pasteboard.setString(c.nodes.map(\.path).joined(separator: "\n"), forType: .string)
    }
    @objc func menuInsertPath(_ sender: Any?) {
        if let c = context(sender) { controller?.insertRemotePaths(c.nodes.map(\.path)) }
    }
    @objc func menuRefresh(_ sender: Any?) { userRefresh() }

    // MARK: - Edits

    /// The name typed for a new folder or a rename.
    func finishName(_ name: String, of node: RemoteNode) {
        if node.kind == .draft { removeDraft(node) }
        if node.kind == .entry && name == node.entry.name { return }
        notices = [:]
        guard Self.isValidName(name) else {
            notices[node.directory] = ["“\(name)” is not a valid name."]
            if node.kind == .entry {
                let row = outline.row(forItem: node)
                if row >= 0 { outline.reloadItem(node) }
            }
            showNotices()
            return
        }
        let target = Self.join(node.directory, name)
        let draft = node.kind == .draft, path = node.path
        edit(in: node.directory) { fs in
            if draft { try await fs.makeDirectory(target) } else { try await fs.move(path, to: target) }
        }
    }

    /// Run one change, then list again; a failure is shown in `folder`.
    private func edit(in folder: String, _ work: @escaping (any RemoteFileSystem) async throws -> Void) {
        guard let fs = fileSystem else { return }
        let login = key
        Task { [weak self] in
            var failure: String?
            do { try await work(fs) } catch { failure = RemoteFilesPanel.text(error) }
            guard let self, self.key == login else { return }
            if let failure { self.notices[folder, default: []].append(failure) }
            self.reload()
        }
    }

    func delete(_ nodes: [RemoteNode]) {
        guard !nodes.isEmpty, let fs = fileSystem else { return }
        let login = key
        confirmDelete(nodes.map(\.entry.name)) { [weak self] confirmed in
            guard confirmed, let self else { return }
            self.notices = [:]
            // Deepest first: a folder selected with its contents is empty by its turn.
            let ordered = nodes.sorted { $0.path.count > $1.path.count }.map { ($0.entry, $0.directory) }
            Task { [weak self] in
                var failures: [(String, String)] = []
                for (entry, folder) in ordered {
                    do {
                        try await fs.remove(entry, in: folder)
                    } catch {
                        failures.append((folder, "\(entry.name): \(RemoteFilesPanel.text(error))"))
                    }
                }
                guard let self, self.key == login else { return }
                for (folder, message) in failures { self.notices[folder, default: []].append(message) }
                self.reload()
            }
        }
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

    /// `name`, else "name 2.ext", "name 3.ext", … : the first one `taken` refuses.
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

    func download(_ nodes: [RemoteNode], to folder: URL, reveal show: Bool) {
        guard let fs = fileSystem else { return }
        for node in nodes where node.kind == .entry && !node.entry.isDirectory {
            // The server chose this name: it must not lead out of `folder`.
            guard Self.isValidName(node.entry.name) else {
                notices[node.directory, default: []].append("“\(node.entry.name)” cannot be a local file name.")
                showNotices()
                continue
            }
            let name = Self.uniqueName(node.entry.name) {
                let path = folder.appendingPathComponent($0).path
                return reservedDownloads.contains(path) || FileManager.default.fileExists(atPath: path)
            }
            startDownload(fs, node.path, to: folder.appendingPathComponent(name), replacing: false) { [weak self] destination, _ in
                if show, let destination { self?.reveal(destination) }
            }
        }
    }

    /// Download into a hidden partial file, so a cancelled or failed transfer leaves nothing behind.
    func startDownload(_ fs: any RemoteFileSystem, _ remote: String, to destination: URL, replacing: Bool,
                       finished: @escaping (URL?, Error?) -> Void) {
        reservedDownloads.insert(destination.path)
        let part = destination.deletingLastPathComponent().appendingPathComponent(".bratty-part-\(UUID().uuidString)")
        var result = destination
        startTransfer(name: destination.lastPathComponent, isUpload: false, login: nil) {
            defer { try? FileManager.default.removeItem(at: part) }
            try await fs.download(remote, to: part)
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
                notices[folder, default: []].append("“\(url.lastPathComponent)” is a folder: only files can be uploaded for now.")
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
                self.notices[folder, default: []].append(RemoteFilesPanel.text(error))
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
        startTransfer(name: name, isUpload: true, login: login) {
            try await fs.store(file, in: folder, as: name, replacing: replacing)
        } finished: { _ in }
    }

    /// Run `work` (three at a time: sshd limits the sessions of a shared connection) with a footer
    /// row. `login`: list again afterwards if the panel still shows it.
    private func startTransfer(name: String, isUpload: Bool, login: AnyHashable?,
                               work: @escaping @MainActor () async throws -> Void,
                               finished: @escaping @MainActor (Error?) -> Void) {
        let transfer = RemoteTransfer(name: name, isUpload: isUpload)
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
            if let failure { transfer.failure = RemoteFilesPanel.text(failure) } else { transfer.done = true }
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
            let row = FlippedView()
            row.identifier = NSUserInterfaceItemIdentifier("\(i)")
            let arrow = NSImageView()
            arrow.image = NSImage(systemSymbolName: transfer.isUpload ? "arrow.up" : "arrow.down",
                                  accessibilityDescription: transfer.isUpload ? "Upload" : "Download")
            let label = NSTextField(labelWithString: transfer.failure.map { "\(transfer.name): \($0)" } ?? transfer.name)
            label.font = .systemFont(ofSize: 11)
            label.lineBreakMode = .byTruncatingTail
            label.toolTip = label.stringValue
            label.textColor = transfer.failure == nil ? .labelColor : .systemRed
            row.addSubview(arrow)
            row.addSubview(label)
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
                button.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: title)
                button.imagePosition = .imageOnly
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
                    v.frame = NSRect(x: 8, y: 8, width: 14, height: 14)
                } else if v is NSProgressIndicator {
                    v.frame = NSRect(x: 28, y: 20, width: max(0, W - 62), height: 8)
                } else if v is NSButton {
                    v.frame = NSRect(x: W - 26, y: 5, width: 20, height: 20)
                } else {
                    v.frame = NSRect(x: 28, y: 4, width: max(0, W - 58), height: 15)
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
    func dropTarget(_ item: Any?) -> (folder: String, row: RemoteNode?)? {
        guard let node = item as? RemoteNode, node.kind == .entry else { return directory.map { ($0, nil) } }
        if node.isFolder { return (node.path, node) }
        if let parent = outline.parent(forItem: node) as? RemoteNode { return (parent.path, parent) }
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

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? RemoteNode, node.kind == .entry, let fs = fileSystem else { return nil }
        guard !node.entry.isDirectory, Self.isValidName(node.entry.name) else {
            if controller?.headless != true { NSSound.beep() }
            return nil
        }
        let remote = node.path
        let promise = RemotePromise(name: node.entry.name) { [weak self] url, done in
            guard let self else { return done(RemoteFSError.cancelled) }
            self.startDownload(fs, remote, to: url, replacing: true) { _, error in done(error) }
        }
        let type = UTType(filenameExtension: (node.entry.name as NSString).pathExtension)
        let provider = NSFilePromiseProvider(fileType: (type.flatMap { $0.conforms(to: .data) ? $0 : nil } ?? .data).identifier,
                                             delegate: promise)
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
            alert.messageText = names.count == 1 ? "Delete “\(names[0])”?" : "Delete \(names.count) items?"
            if names.count > 1 { alert.accessoryView = Self.nameList(names) }
            alert.informativeText = "This removes it from the server. You can’t undo this."
            alert.addButton(withTitle: "Delete").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { done($0 == .alertFirstButtonReturn) }
        }
        resolveClash = { [weak self] names, noReplace, done in
            guard let window = self?.window else { return done(.skip) }
            let alert = NSAlert()
            alert.messageText = names.count == 1 ? "“\(names[0])” already exists." : "\(names.count) names already exist."
            let listed = names.prefix(10).joined(separator: "\n") + (names.count > 10 ? "\n…" : "")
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
    var remoteFilesShown: Bool { remoteFilesPanel.map { !$0.isHidden } ?? false }

    @objc func menuToggleRemoteFiles(_ s: Any?) { toggleRemoteFiles(fromKeyboard: NSApp.currentEvent?.type == .keyDown) }

    /// View > Remote Files (⌥⌘F). Shows or hides the panel; on one that opened by itself the
    /// shortcut collapses it to the rail instead, and on a collapsed one both expand it.
    public func toggleRemoteFiles(fromKeyboard: Bool = false) {
        if let panel = remoteFilesPanel, !panel.isHidden {
            if panel.isCollapsed {
                panel.setCollapsed(false)
                syncRemoteFiles()
            } else if fromKeyboard && !remoteFilesByHand {
                panel.collapseClicked(nil)
            } else {
                remoteFilesByHand = false
                // Hidden by hand: stays so until this ssh session ends.
                if let pane = model.selected?.focusedPane, let target = remoteFilesTarget(pane) {
                    remoteFilesDismissed[pane.id] = target.key
                }
                setRemoteFilesShown(false)
            }
        } else {
            remoteFilesByHand = true
            if let id = model.selected?.focusedPane?.id { remoteFilesDismissed[id] = nil }
            setRemoteFilesShown(true)
            remoteFilesPanel?.setCollapsed(false)
            syncRemoteFiles()
        }
    }

    private func setRemoteFilesShown(_ shown: Bool) {
        guard shown != remoteFilesShown else { return }
        if shown {
            let panel = remoteFilesPanel ?? RemoteFilesPanel(controller: self)
            remoteFilesPanel = panel
            if panel.superview == nil { root.addSubview(panel) }
            panel.isHidden = false
        } else if let panel = remoteFilesPanel {
            let hadFocus = (window.firstResponder as? NSView)?.isDescendant(of: panel) ?? false
            panel.stop()
            panel.isHidden = true
            if hadFocus { focusCurrent() }
        }
        remoteFilesMenuItem?.state = remoteFilesShown ? .on : .off
        root.needsLayout = true
        root.layoutSubtreeIfNeeded()
    }

    /// Show or hide the panel for the focused pane's ssh, and point it at that login.
    func syncRemoteFiles() {
        let auto = settings.remoteFilesAutoOpen
        // Nothing to decide and nothing to point: skip the process lookup.
        guard auto || remoteFilesShown else { return }
        // A session that ended takes its manual hide with it.
        if !remoteFilesDismissed.isEmpty {
            let panes = model.workspaces.flatMap(\.panes)
            for (id, key) in remoteFilesDismissed where panes.first(where: { $0.id == id }).flatMap(remoteFilesTarget)?.key != key {
                remoteFilesDismissed[id] = nil
            }
        }
        let pane = model.selected?.focusedPane
        // An editor tab is focused: the panel stays on the session it came from.
        if pane?.content != nil { return }
        let target = pane.flatMap(remoteFilesTarget)
        let wanted = auto && target != nil && pane.map { remoteFilesDismissed[$0.id] == nil } == true
        setRemoteFilesShown(remoteFilesByHand || wanted)
        guard let panel = remoteFilesPanel, !panel.isHidden else { return }
        panel.follow(target, paneID: pane?.id)
    }

    /// A title change marks a command starting or ending. The shell titles the pane just before the
    /// command's process exists, so look once now and once shortly after.
    func remoteFilesTitleChanged() {
        guard remoteFilesShown || settings.remoteFilesAutoOpen else { return }
        syncRemoteFiles()
        remoteFilesRecheck?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.syncRemoteFiles() } }
        remoteFilesRecheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func remoteFilesTarget(_ pane: Pane) -> RemoteFilesTarget? {
        if let remoteFilesProvider { return remoteFilesProvider(pane) }
        guard let destination = SSHSession.destination(foregroundPID: pane.surface.foregroundPID) else { return nil }
        return RemoteFilesTarget(key: AnyHashable(destination)) { SFTPFileSystem(destination: destination) }
    }

    /// Type remote paths, quoted, into the focused pane (no Return).
    func insertRemotePaths(_ paths: [String]) {
        guard let pane = model.selected?.focusedPane, !pane.surface.inputHeld,
              !paths.contains(where: RemoteFilesPanel.hasControlCharacters) else {
            if !headless { NSSound.beep() }
            return
        }
        let text = paths.map(RemoteFilesPanel.shellQuoted).joined(separator: " ")
        log("insert remote path \(text)")
        pane.surface.sendText(text)
        window.makeFirstResponder(pane.focusTarget)
    }
}
