import AppKit
import BrattyTokens
import UniformTypeIdentifiers

private typealias T = BrattyTokens

/// What the panel shows for one pane: the login's identity and how to reach it.
struct RemoteFilesTarget {
    /// Equal keys are the same login (the directory is remembered per login).
    let key: AnyHashable
    let makeFileSystem: @MainActor () -> any RemoteFileSystem
}

/// One outline row: an entry, or a loading / error / new-folder row in place.
@MainActor
final class RemoteNode: NSObject {
    enum Kind: Equatable { case entry, loading, error(String), draft }
    let kind: Kind
    var entry: RemoteEntry
    /// The folder the row is in.
    let directory: String
    /// Folders: nil until first expanded.
    var children: [RemoteNode]?

    var path: String { RemoteFilesPanel.join(directory, entry.name) }
    var isFolder: Bool { kind == .entry && entry.isDirectory }
    var isItem: Bool { kind == .entry || kind == .draft }

    init(_ kind: Kind, directory: String, entry: RemoteEntry? = nil) {
        self.kind = kind
        self.directory = directory
        self.entry = entry ?? RemoteEntry(name: "", isDirectory: false, isSymlink: false, size: 0, modified: nil, permissions: "")
    }
}

/// Keys the panel takes while its list has the keyboard.
final class RemoteOutlineView: NSOutlineView {
    var onKey: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
}

/// A cell that places its icon and text itself, so they follow the column at every width.
final class RemoteCell: NSTableCellView {
    var badge: NSImageView?
    override func resizeSubviews(withOldSize oldSize: NSSize) { place() }
    override func layout() {
        super.layout()
        place()
    }
    func place() {
        let y = (bounds.height - 16) / 2
        imageView?.frame = NSRect(x: 1, y: y, width: 16, height: 16)
        badge?.frame = NSRect(x: 0, y: y + 7, width: 9, height: 9)
        let x: CGFloat = imageView == nil ? 0 : 21
        textField?.frame = NSRect(x: x, y: y, width: max(0, bounds.width - x), height: 16)
    }
}

/// The remote file explorer on the trailing side of the window. It follows the focused pane's ssh
/// login and reads nothing while hidden. Operations, transfers and drag and drop: RemoteFilesMenu.swift.
@MainActor
final class RemoteFilesPanel: FlippedView, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    static let minWidth: CGFloat = 200, maxWidth: CGFloat = 600, defaultWidth: CGFloat = 320
    static let widthKey = "remoteFilesWidth", collapsedKey = "remoteFilesCollapsed"
    static let railWidth: CGFloat = 28
    /// Below this panel width the Modified column hides.
    static let modifiedBreakpoint: CGFloat = 280
    static let nameMinWidth: CGFloat = 120
    static let noSessionText = "No SSH session in this pane"
    static let noSessionHint = "Run ssh user@host here to browse that machine’s files."

    weak var controller: BrattyController?

    let titleLabel = NSTextField(labelWithString: "")
    let upButton = NSButton(), refreshButton = NSButton(), uploadButton = NSButton()
    let pathControl = NSPathControl()
    let scroll = NSScrollView()
    let outline = RemoteOutlineView()
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    let hintLabel = NSTextField(wrappingLabelWithString: "")
    let footer = NSScrollView()
    let footerRows = FlippedView()
    let resizeHandle = SidebarResizeHandle()
    let collapseButton = NSButton(), railButton = NSButton()
    /// Everything but the rail.
    private let body = FlippedView()
    private var fitting = false

    // The login shown.
    private(set) var fileSystem: (any RemoteFileSystem)?
    private(set) var key: AnyHashable?
    private var paneID: String?
    /// The folder shown as the root; nil until the login directory is known.
    private(set) var directory: String?
    private var remembered: [AnyHashable: String] = [:]
    private(set) var roots: [RemoteNode] = []
    private var expanded: Set<String> = []
    /// Failures of operations, shown as rows in the folder they happened in until the next one.
    var notices: [String: [String]] = [:]
    private var rootTask: Task<Void, Never>?
    private var childTasks: [String: Task<Void, Never>] = [:]

    // Inline name editing.
    private(set) var editing: RemoteNode?
    private(set) weak var editingField: NSTextField?
    private var reloadAfterEdit = false

    // Transfers (RemoteFilesMenu.swift).
    var transfers: [RemoteTransfer] = []
    var runningTransfers = 0
    var transferQueue: [CheckedContinuation<Void, Never>] = []
    /// Local paths downloads in flight will take.
    var reservedDownloads: Set<String> = []

    // Seams: the real sheets and Finder, replaced by the headless tests.
    var downloadsDirectory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    var chooseFiles: (@escaping ([URL]) -> Void) -> Void = { _ in }
    var chooseFolder: (@escaping (URL) -> Void) -> Void = { _ in }
    var confirmDelete: ([String], @escaping (Bool) -> Void) -> Void = { _, done in done(false) }
    /// Names that are taken; `noReplace` says why Replace must not be offered for them.
    var resolveClash: (_ names: [String], _ noReplace: String?, @escaping (RemoteClashChoice) -> Void) -> Void = { _, _, done in done(.skip) }
    /// How long a finished transfer stays listed.
    var transferLinger: Duration = .seconds(3)

    init(controller: BrattyController) {
        self.controller = controller
        super.init(frame: .zero)
        build()
        if controller.headless {
            reveal = { _ in }
        } else {
            installSheets()
        }
        showNoSession()
    }
    required init?(coder: NSCoder) { fatalError() }

    var width: CGFloat {
        get {
            let w = controller?.defaults.double(forKey: Self.widthKey) ?? 0
            return w > 0 ? Self.clamp(CGFloat(w)) : Self.defaultWidth
        }
        set {
            controller?.defaults.set(Double(Self.clamp(newValue)), forKey: Self.widthKey)
            superview?.needsLayout = true
        }
    }
    /// Collapsed to the rail: nothing is listed. Remembered across panes and launches.
    var isCollapsed: Bool { controller?.defaults.bool(forKey: Self.collapsedKey) ?? false }
    func setCollapsed(_ collapsed: Bool) {
        controller?.defaults.set(collapsed, forKey: Self.collapsedKey)
        if collapsed { stop() }
        applyCollapsed()
        superview?.needsLayout = true
        superview?.layoutSubtreeIfNeeded()
    }
    private func applyCollapsed() {
        body.isHidden = isCollapsed
        railButton.isHidden = !isCollapsed
        needsLayout = true
    }
    @objc func collapseClicked(_ sender: Any?) {
        let hadFocus = hasKeyFocus
        setCollapsed(true)
        if hadFocus { controller?.focusCurrent() }
    }
    @objc func railClicked(_ sender: Any?) {
        setCollapsed(false)
        controller?.syncRemoteFiles()
    }

    static func clamp(_ w: CGFloat) -> CGFloat { min(max(w, minWidth), maxWidth) }

    nonisolated static func join(_ directory: String, _ name: String) -> String {
        directory.hasSuffix("/") ? directory + name : directory + "/" + name
    }
    nonisolated static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
    /// A name Bratty may create, or take from a server as a local file name.
    nonisolated static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
            && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
    static func text(_ error: Error) -> String {
        switch error as? RemoteFSError {
        case .notConnected(let s), .failed(let s): return s
        case .invalidName(let s): return "Invalid name: \(s)"
        case .cancelled: return "Cancelled"
        case nil: return error.localizedDescription
        }
    }

    // MARK: - Building

    private func build() {
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = T.Colors.textPrimary.nsColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        for (button, symbol, label, action) in [(upButton, "chevron.up", "Up", #selector(goUp(_:))),
                                                (refreshButton, "arrow.clockwise", "Refresh", #selector(refreshClicked(_:))),
                                                (uploadButton, "square.and.arrow.up", "Upload", #selector(uploadClicked(_:))),
                                                (collapseButton, "chevron.right", "Collapse Remote Files", #selector(collapseClicked(_:))),
                                                (railButton, "folder", "Show Remote Files", #selector(railClicked(_:)))] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.imagePosition = .imageOnly
            button.bezelStyle = .texturedRounded
            button.isBordered = false
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.target = self
            button.action = action
        }
        pathControl.pathStyle = .standard
        pathControl.controlSize = .small
        pathControl.font = .systemFont(ofSize: 11)
        pathControl.isEditable = false
        pathControl.target = self
        pathControl.action = #selector(pathClicked(_:))
        pathControl.setAccessibilityLabel("Current folder")

        for (id, title, width, min, max) in [("name", "Name", 150.0, Self.nameMinWidth, 1000.0), ("size", "Size", 72.0, 48.0, 140.0),
                                             ("modified", "Modified", 96.0, 60.0, 160.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = min
            column.maxWidth = max
            column.resizingMask = .userResizingMask
            column.headerCell.alignment = id == "name" ? .left : .right
            column.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
            if id == "name" { column.resizingMask = [.userResizingMask, .autoresizingMask] }
            outline.addTableColumn(column)
        }
        outline.outlineTableColumn = outline.tableColumns[0]
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.autoresizesOutlineColumn = false
        outline.style = .plain
        outline.rowHeight = 24
        outline.intercellSpacing = NSSize(width: 4, height: 2)
        outline.indentationPerLevel = 14
        outline.floatsGroupRows = false
        outline.allowsMultipleSelection = true
        outline.allowsTypeSelect = true
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked(_:))
        outline.setAccessibilityLabel("Remote files")
        outline.onKey = { [weak self] in self?.handleKey($0) ?? false }
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.setDraggingSourceOperationMask([], forLocal: true)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        outline.menu = menu
        outline.autoresizingMask = [.width]
        // After the columns exist: restores the widths the user dragged.
        outline.autosaveName = "remoteFiles"
        outline.autosaveTableColumns = true
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true

        for label in [messageLabel, hintLabel] {
            label.alignment = .center
            label.isSelectable = false
        }
        messageLabel.font = .systemFont(ofSize: 12, weight: .medium)
        messageLabel.textColor = T.Colors.textPrimary.nsColor
        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = T.Colors.textTertiary.nsColor

        footer.documentView = footerRows
        footer.hasVerticalScroller = true
        footer.autohidesScrollers = true
        footer.drawsBackground = false
        footer.isHidden = true

        resizeHandle.onDrag = { [weak self] x in
            guard let self else { return }
            self.width = self.frame.width - x
        }
        for v in [titleLabel, upButton, refreshButton, uploadButton, pathControl, scroll, messageLabel, hintLabel, footer, resizeHandle] as [NSView] {
            body.addSubview(v)
        }
        body.addSubview(collapseButton)
        addSubview(body)
        addSubview(railButton)
        applyCollapsed()
        upButton.nextKeyView = refreshButton
        refreshButton.nextKeyView = uploadButton
        uploadButton.nextKeyView = pathControl
        pathControl.nextKeyView = outline
        outline.nextKeyView = upButton
    }

    override func mouseDown(with event: NSEvent) {
        if isCollapsed { railClicked(nil) } else { super.mouseDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        T.Colors.windowBackground.nsColor.setFill()
        bounds.fill()
        T.Colors.separator.nsColor.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }

    override func layout() {
        super.layout()
        let W = bounds.width, H = bounds.height
        body.frame = bounds
        railButton.frame = NSRect(x: 3, y: 5, width: 22, height: 22)
        var x = W - 6
        for button in [collapseButton, uploadButton, refreshButton, upButton] {
            x -= 24
            button.frame = NSRect(x: x, y: 5, width: 22, height: 22)
        }
        titleLabel.frame = NSRect(x: 10, y: 8, width: max(0, x - 14), height: 17)
        pathControl.frame = NSRect(x: 8, y: 31, width: max(0, W - 16), height: 22)
        let top: CGFloat = 58
        let footerHeight = transfers.isEmpty ? 0 : CGFloat(min(transfers.count, 4)) * RemoteTransfer.rowHeight
        scroll.frame = NSRect(x: 1, y: top, width: W - 1, height: max(0, H - top - footerHeight))
        footer.frame = NSRect(x: 1, y: H - footerHeight, width: W - 1, height: footerHeight)
        let textWidth = max(0, W - 32)
        let mh = messageLabel.sizeThatFits(NSSize(width: textWidth, height: 400)).height
        let hh = hintLabel.sizeThatFits(NSSize(width: textWidth, height: 200)).height
        let y = max(top + 8, (H - mh - hh - 6) / 2)
        messageLabel.frame = NSRect(x: 16, y: y, width: textWidth, height: mh)
        hintLabel.frame = NSRect(x: 16, y: y + mh + 6, width: textWidth, height: hh)
        resizeHandle.frame = NSRect(x: 0, y: 0, width: 6, height: H)
        layoutTransfers()
        fitColumns()
    }

    /// Name takes what Size and Modified leave, so the list never scrolls sideways.
    private func fitColumns() {
        guard !fitting, !isCollapsed, scroll.frame.width > 0 else { return }
        fitting = true
        defer { fitting = false }
        scroll.tile()
        let columns = outline.tableColumns
        let name = columns[0], size = columns[1], modified = columns[2]
        let gap = outline.intercellSpacing.width
        let clip = scroll.contentView.bounds.width
        let hide = bounds.width < Self.modifiedBreakpoint || clip - size.width - modified.width - 3 * gap < Self.nameMinWidth
        if modified.isHidden != hide { modified.isHidden = hide }
        // Widths dragged in a wider panel give way rather than overflow.
        if hide { size.width = min(size.width, clip - Self.nameMinWidth - 2 * gap) }
        let others = columns.dropFirst().filter { !$0.isHidden }.reduce(0) { $0 + $1.width + gap }
        name.width = max(Self.nameMinWidth, floor(clip - others - gap))
        outline.setFrameSize(NSSize(width: clip, height: outline.frame.height))
        outline.headerView?.needsDisplay = true
    }

    func outlineViewColumnDidResize(_ notification: Notification) {
        guard !fitting, let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn else { return }
        // Dragging Name's divider moves the space between Name and Size.
        if column === outline.tableColumns.first, outline.headerView?.resizedColumn == 0, let old = notification.userInfo?["NSOldWidth"] as? CGFloat {
            fitting = true
            outline.tableColumns[1].width -= column.width - old
            fitting = false
        }
        fitColumns()
    }

    // MARK: - Following the focused pane

    /// The focused pane (or what runs in it) may have changed.
    func follow(_ target: RemoteFilesTarget?, paneID: String?) {
        guard !isHidden, !isCollapsed else { return }
        let paneChanged = paneID != self.paneID
        self.paneID = paneID
        guard let target else {
            if key != nil { reset() }
            showNoSession()
            return
        }
        if target.key != key {
            reset()
            key = target.key
            let fs = target.makeFileSystem()
            fileSystem = fs
            directory = remembered[target.key]
            titleLabel.stringValue = fs.displayName
            reload()
        } else if paneChanged {
            reload()
        }
    }

    /// Hidden: nothing more is read (transfers go on).
    func stop() {
        cancelEdit()
        cancelListings()
        paneID = nil
    }

    private func reset() {
        cancelEdit()
        cancelListings()
        key = nil
        fileSystem = nil
        directory = nil
        notices = [:]
        expanded = []
        roots = []
        outline.reloadData()
    }

    private func cancelListings() {
        rootTask?.cancel()
        rootTask = nil
        childTasks.values.forEach { $0.cancel() }
        childTasks = [:]
    }

    private func showNoSession() {
        titleLabel.stringValue = "Remote Files"
        showMessage(Self.noSessionText, hint: Self.noSessionHint)
        updateHeader()
    }

    private func showMessage(_ message: String?, hint: String = "") {
        messageLabel.stringValue = message ?? ""
        hintLabel.stringValue = hint
        messageLabel.isHidden = message == nil
        hintLabel.isHidden = message == nil
        scroll.isHidden = message != nil
        needsLayout = true
    }

    private func updateHeader() {
        upButton.isEnabled = directory != nil && directory != "/"
        refreshButton.isEnabled = true
        uploadButton.isEnabled = directory != nil && messageLabel.isHidden
        var titles: [String] = []
        if let directory { titles = ["/"] + directory.split(separator: "/").map(String.init) }
        pathControl.pathItems = titles.map {
            let item = NSPathControlItem()
            item.title = $0
            return item
        }
        pathControl.isHidden = titles.isEmpty
    }

    // MARK: - Listing

    /// List the shown folder again (and the expanded ones); what is on screen stays meanwhile.
    func reload() {
        guard !isHidden, !isCollapsed, let fs = fileSystem else { return }
        if editing != nil { reloadAfterEdit = true; return }
        cancelListings()
        showMessage(nil)
        updateHeader()
        let wanted = directory
        if wanted == nil || !roots.contains(where: { $0.directory == wanted && $0.kind == .entry }) {
            roots = [RemoteNode(.loading, directory: wanted ?? "")]
            outline.reloadData()
        }
        rootTask = Task { [weak self] in
            do {
                let path: String
                if let wanted { path = wanted } else { path = try await fs.home() }
                try Task.checkCancellation()
                let list = try await fs.list(path)
                try Task.checkCancellation()
                self?.showRoot(list, at: path)
            } catch {
                guard !Task.isCancelled else { return }
                self?.showFailure(error)
            }
        }
    }

    private func showRoot(_ list: [RemoteEntry], at path: String) {
        guard editing == nil else { reloadAfterEdit = true; return }
        directory = path
        if let key { remembered[key] = path }
        var old: [String: [RemoteNode]] = [:]
        forEachNode { if $0.isFolder, let c = $0.children { old[$0.path] = c } }
        let selected = Set(selectedNodes.map(\.path))
        roots = nodes(list, in: path)
        for node in roots where node.isFolder { node.children = old[node.path] }
        showMessage(nil)
        updateHeader()
        outline.reloadData()
        reexpand(roots, refresh: true)
        select(paths: selected)
    }

    private func showFailure(_ error: Error) {
        roots = []
        outline.reloadData()
        if case .notConnected(let message) = error as? RemoteFSError {
            showMessage(message, hint: "Press Refresh to try again.")
        } else {
            roots = [RemoteNode(.error(Self.text(error)), directory: directory ?? "")]
            outline.reloadData()
        }
        updateHeader()
    }

    private func nodes(_ list: [RemoteEntry], in folder: String) -> [RemoteNode] {
        let failures = (notices[folder] ?? []).map { RemoteNode(.error($0), directory: folder) }
        return failures + sorted(list.filter { $0.name != "." && $0.name != ".." }
            .map { RemoteNode(.entry, directory: folder, entry: $0) })
    }

    private func loadChildren(of node: RemoteNode) {
        guard let fs = fileSystem else { return }
        let path = node.path
        childTasks[path]?.cancel()
        childTasks[path] = Task { [weak self, weak node] in
            let result: Result<[RemoteEntry], Error>
            do { result = .success(try await fs.list(path)) } catch { result = .failure(error) }
            guard !Task.isCancelled, let self, let node else { return }
            self.childTasks[path] = nil
            self.showChildren(result, of: node)
        }
    }

    private func showChildren(_ result: Result<[RemoteEntry], Error>, of node: RemoteNode) {
        guard editing == nil else { reloadAfterEdit = true; return }
        switch result {
        case .success(let list):
            var old: [String: [RemoteNode]] = [:]
            for c in node.children ?? [] where c.isFolder { old[c.path] = c.children }
            let children = nodes(list, in: node.path)
            for c in children where c.isFolder { c.children = old[c.path] }
            node.children = children
        case .failure(let error):
            node.children = [RemoteNode(.error(Self.text(error)), directory: node.path)]
        }
        outline.reloadItem(node, reloadChildren: true)
        reexpand(node.children ?? [], refresh: true)
    }

    private func reexpand(_ nodes: [RemoteNode], refresh: Bool) {
        for node in nodes where node.isFolder && expanded.contains(node.path) {
            let stale = node.children != nil
            outline.expandItem(node)
            if stale && refresh { loadChildren(of: node) } else if stale { reexpand(node.children ?? [], refresh: false) }
        }
    }

    /// Re-root on `path`.
    func show(directory path: String) {
        guard fileSystem != nil else { return }
        cancelEdit()
        notices = [:]
        expanded = []
        roots = []
        directory = path
        if let key { remembered[key] = path }
        outline.reloadData()
        reload()
    }

    /// Refresh asked by the user: old failures go too.
    func userRefresh() {
        notices = [:]
        controller?.syncRemoteFiles()
        reload()
    }

    /// Show the current notices without listing anything.
    func showNotices() {
        for folder in notices.keys {
            let rows = (notices[folder] ?? []).map { RemoteNode(.error($0), directory: folder) }
            func replace(_ list: [RemoteNode]) -> [RemoteNode] {
                rows + list.filter { if case .error = $0.kind { return false } else { return true } }
            }
            if folder == directory {
                roots = replace(roots)
            } else {
                forEachNode { if $0.isFolder && $0.path == folder { $0.children = replace($0.children ?? []) } }
            }
        }
        outline.reloadData()
        reexpand(roots, refresh: false)
    }

    func forEachNode(_ body: (RemoteNode) -> Void) {
        func walk(_ list: [RemoteNode]) {
            for node in list {
                body(node)
                walk(node.children ?? [])
            }
        }
        walk(roots)
    }

    var selectedNodes: [RemoteNode] {
        outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? RemoteNode }.filter { $0.kind == .entry }
    }

    private func select(paths: Set<String>) {
        var rows = IndexSet()
        for row in 0..<outline.numberOfRows {
            if let n = outline.item(atRow: row) as? RemoteNode, n.kind == .entry, paths.contains(n.path) { rows.insert(row) }
        }
        outline.selectRowIndexes(rows, byExtendingSelection: false)
    }

    // MARK: - Actions

    @objc func goUp(_ sender: Any?) {
        guard let directory, directory != "/" else { return }
        show(directory: Self.parent(directory))
    }
    @objc func refreshClicked(_ sender: Any?) { userRefresh() }
    @objc func uploadClicked(_ sender: Any?) {
        guard let directory else { return }
        chooseFiles { [weak self] in self?.upload($0, into: directory) }
    }
    @objc func pathClicked(_ sender: Any?) {
        guard let item = pathControl.clickedPathItem, let i = pathControl.pathItems.firstIndex(of: item) else { return }
        showPathComponent(i)
    }
    /// The `index`th component of the path control (0 is "/").
    func showPathComponent(_ index: Int) {
        guard let directory else { return }
        let parts = directory.split(separator: "/").prefix(index)
        show(directory: "/" + parts.joined(separator: "/"))
    }
    @objc func doubleClicked(_ sender: Any?) {
        if let node = outline.item(atRow: outline.clickedRow) as? RemoteNode { open(node) }
    }

    /// Double-click or ⌘↓: a folder becomes the root, a file opens in an editor tab.
    func open(_ node: RemoteNode) {
        guard node.kind == .entry else { return }
        if node.entry.isDirectory {
            show(directory: node.path)
        } else {
            if let fileSystem { controller?.openRemoteFile(fileSystem, path: node.path) }
        }
    }

    private var hasKeyFocus: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) ?? false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !isHidden, editing == nil, event.type == .keyDown, hasKeyFocus,
           event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command {
            if event.keyCode == 126 { goUp(nil); return true }
            if event.keyCode == 125 {
                if let node = selectedNodes.first { open(node) }
                return true
            }
            if event.charactersIgnoringModifiers?.lowercased() == "r" { userRefresh(); return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        switch event.keyCode {
        case 51, 117:
            if !selectedNodes.isEmpty { delete(selectedNodes) }
            return true
        case 36, 76:
            if selectedNodes.count == 1 { beginEditing(selectedNodes[0]) }
            return true
        default:
            return false
        }
    }

    // MARK: - Inline editing

    func beginEditing(_ node: RemoteNode) {
        cancelEdit()
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
        guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView,
              let field = cell.textField else { return }
        editing = node
        editingField = field
        field.isEditable = true
        field.delegate = self
        window?.makeFirstResponder(field)
    }

    func commitEdit(_ name: String) {
        guard let node = endEdit() else { return }
        finishName(name, of: node)
        afterEdit()
    }

    func cancelEdit() {
        guard let field = editingField, let node = endEdit() else { return }
        field.stringValue = node.entry.name
        if node.kind == .draft { removeDraft(node) }
        afterEdit()
    }

    private func endEdit() -> RemoteNode? {
        guard let node = editing else { return nil }
        editing = nil
        editingField?.isEditable = false
        editingField?.delegate = nil
        editingField = nil
        return node
    }

    private func afterEdit() {
        guard reloadAfterEdit else { return }
        reloadAfterEdit = false
        reload()
    }

    func removeDraft(_ node: RemoteNode) {
        roots.removeAll { $0 === node }
        forEachNode { $0.children?.removeAll { $0 === node } }
        outline.reloadData()
        reexpand(roots, refresh: false)
    }

    /// Insert the new-folder row in `parent` (nil: the root) and start naming it.
    func insertDraft(in parent: RemoteNode?) {
        guard let folder = parent?.path ?? directory else { return }
        var taken: Set<String> = []
        for n in parent?.children ?? roots where n.kind == .entry { taken.insert(n.entry.name) }
        var name = "untitled folder", i = 1
        while taken.contains(name) { i += 1; name = "untitled folder \(i)" }
        let draft = RemoteNode(.draft, directory: folder, entry: RemoteEntry(
            name: name, isDirectory: true, isSymlink: false, size: 0, modified: nil, permissions: ""))
        if let parent {
            parent.children = [draft] + (parent.children ?? [])
            outline.reloadItem(parent, reloadChildren: true)
        } else {
            roots.insert(draft, at: 0)
            outline.reloadData()
            reexpand(roots, refresh: false)
        }
        beginEditing(draft)
    }

    /// Expand a folder and wait for its listing.
    func expandAndLoad(_ node: RemoteNode) async {
        outline.expandItem(node)
        await childTasks[node.path]?.value
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitEdit(textView.string)
        } else if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            textView.string = editing?.entry.name ?? ""
            cancelEdit()
        } else {
            return false
        }
        window?.makeFirstResponder(outline)
        return true
    }

    /// Focus moved elsewhere while naming: keep what was typed, like Finder.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === editingField else { return }
        commitEdit(field.stringValue)
    }

    // MARK: - Outline

    private func list(_ item: Any?) -> [RemoteNode] { (item as? RemoteNode).map { $0.children ?? [] } ?? roots }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { list(item).count }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { list(item)[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? RemoteNode else { return false }
        return node.isFolder
    }
    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? RemoteNode else { return }
        expanded.insert(node.path)
        guard node.children == nil else { return }
        node.children = [RemoteNode(.loading, directory: node.path)]
        loadChildren(of: node)
    }
    func outlineViewItemWillCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? RemoteNode else { return }
        expanded.remove(node.path)
        // A failed listing is tried again on the next expand.
        if node.children?.contains(where: { if case .error = $0.kind { return true } else { return false } }) == true {
            node.children = nil
        }
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { !((item as? RemoteNode)?.isItem ?? true) }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as? RemoteNode)?.isItem ?? false }
    func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { (item as? RemoteNode)?.isFolder ?? false }
    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        guard tableColumn?.identifier.rawValue != "size", tableColumn?.identifier.rawValue != "modified" else { return nil }
        return (item as? RemoteNode)?.entry.name
    }

    static let relativeDates = RelativeDateTimeFormatter()
    static let byteCounts: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    static func icon(for entry: RemoteEntry) -> NSImage {
        let type = entry.isDirectory ? .folder : UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? RemoteNode else { return nil }
        let cell = RemoteCell()
        let field = NSTextField(labelWithString: "")
        field.font = .systemFont(ofSize: 12)
        field.lineBreakMode = .byTruncatingMiddle
        field.cell?.usesSingleLineMode = true
        cell.addSubview(field)
        cell.textField = field
        switch node.kind {
        case .loading:
            field.stringValue = "Loading…"
            field.textColor = T.Colors.textTertiary.nsColor
        case .error(let message):
            field.stringValue = "⚠︎ " + message
            field.textColor = .systemRed
            field.lineBreakMode = .byTruncatingTail
            field.toolTip = message
            cell.toolTip = message
        case .entry, .draft:
            switch tableColumn?.identifier.rawValue {
            case "size":
                field.stringValue = node.entry.isDirectory ? "" : Self.byteCounts.string(fromByteCount: node.entry.size)
                field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
                field.alignment = .right
                field.textColor = T.Colors.textSecondary.nsColor
            case "modified":
                field.stringValue = node.entry.modified.map { Self.relativeDates.localizedString(for: $0, relativeTo: Date()) } ?? ""
                field.alignment = .right
                field.textColor = T.Colors.textSecondary.nsColor
            default:
                field.alignment = .left
                let image = NSImageView()
                image.image = Self.icon(for: node.entry)
                image.setAccessibilityLabel(node.entry.isDirectory ? "Folder" : "File")
                cell.addSubview(image)
                cell.imageView = image
                if node.entry.isSymlink {
                    let badge = NSImageView()
                    badge.image = NSImage(systemSymbolName: "arrowshape.turn.up.right.fill", accessibilityDescription: "Alias")
                    cell.addSubview(badge)
                    cell.badge = badge
                }
                field.stringValue = node.entry.name
            }
        }
        cell.place()
        return cell
    }

    // MARK: - Sorting

    private func sorted(_ list: [RemoteNode]) -> [RemoteNode] {
        let sort = outline.sortDescriptors.first
        let key = sort?.key ?? "name", ascending = sort?.ascending ?? true
        return list.sorted { a, b in
            if a.entry.isDirectory != b.entry.isDirectory { return a.entry.isDirectory }
            var order = ComparisonResult.orderedSame
            if key == "size", a.entry.size != b.entry.size {
                order = a.entry.size < b.entry.size ? .orderedAscending : .orderedDescending
            } else if key == "modified" {
                order = (a.entry.modified ?? .distantPast).compare(b.entry.modified ?? .distantPast)
            }
            if order == .orderedSame { order = a.entry.name.localizedStandardCompare(b.entry.name) }
            return order == (ascending ? .orderedAscending : .orderedDescending)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        cancelEdit()
        func resort(_ list: [RemoteNode]) -> [RemoteNode] {
            for n in list { if let c = n.children { n.children = resort(c) } }
            return list.filter { $0.kind != .entry } + sorted(list.filter { $0.kind == .entry })
        }
        let selected = Set(selectedNodes.map(\.path))
        roots = resort(roots)
        outline.reloadData()
        reexpand(roots, refresh: false)
        select(paths: selected)
    }
}
