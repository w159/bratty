import AppKit
import BrattyProjects
import BrattyTokens
import BrattyWorkspace

private typealias T = BrattyTokens

/// What the page shows for one pane: where the files are and how to reach them.
struct RemoteFilesTarget {
    /// Equal keys are the same login (the directory is remembered per login). Local: `localKey`.
    let key: AnyHashable
    /// The pane's folder; nil: the login directory.
    var directory: String?
    let makeFileSystem: @MainActor () -> any RemoteFileSystem

    static let localKey = AnyHashable("local")
    var isLocal: Bool { key == Self.localKey }
}

/// The Files page of the right sidebar (it replaced the Remote Files panel): crumbs, a "..." menu and a tree. It follows the focused
/// pane's folder (local or over ssh) unless pinned, and reads nothing while hidden.
/// Rows: FileTreeView.swift. Menus, operations, transfers, drag and drop: FilesPageMenu.swift.
@MainActor
final class FilesPage: FlippedView, SidePanelPage, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    static let headerHeight: CGFloat = 38
    static let filterHeight: CGFloat = 30
    /// From this width rows also show size and date.
    static let detailBreakpoint: CGFloat = 520
    static let hiddenKey = "filesHideHidden", sortKey = "filesSortKey", descendingKey = "filesSortDescending"

    static func register() {
        SidePanelPages.make[.files] = { FilesPage(controller: $0) }
    }

    weak var controller: BrattyController?
    var view: NSView { self }

    let folderIcon = FolderMark()
    let crumbBar = FlippedView()
    private(set) var crumbs: [(title: String, path: String)] = []
    let pinButton = NSButton(), moreButton = NSButton()
    let filterBar = FlippedView()
    private let filterLabel = NSTextField(labelWithString: "")
    private let filterClear = NSButton()
    private let filterIcon = NSImageView()
    let scroll = NSScrollView()
    let outline = FileOutlineView()
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    let hintLabel = NSTextField(wrappingLabelWithString: "")
    let retryButton = NSButton()
    let spinner = NSProgressIndicator()
    let footer = NSScrollView()
    let footerRows = FlippedView()

    // What is shown.
    var fileSystem: (any RemoteFileSystem)?
    private(set) var key: AnyHashable?
    private var makeFileSystem: (@MainActor () -> any RemoteFileSystem)?
    private(set) var paneID: String?
    /// The folder shown as the root; nil until the login directory is known.
    private(set) var directory: String?
    private(set) var home: String?
    /// The pane's folder as last seen: only a change moves the tree.
    private var followed: String?
    private(set) var pinned = false
    private var remembered: [AnyHashable: String] = [:]
    private(set) var roots: [FileNode] = []
    private var expanded: Set<String> = []
    private(set) var filter = ""
    /// Absolute path to the change under it; local folders only.
    private(set) var gitMarks: [String: FileChange.Kind] = [:]
    /// Failures of operations, shown as rows in the folder they happened in until the next one.
    var notices: [String: [String]] = [:]
    private var rootTask: Task<Void, Never>?
    private var gitTask: Task<Void, Never>?
    private var childTasks: [String: Task<Void, Never>] = [:]
    private var shown = false

    // Inline name editing.
    private(set) var editing: FileNode?
    private(set) weak var editingField: NSTextField?
    private var reloadAfterEdit = false

    // Transfers (FilesPageMenu.swift).
    var transfers: [RemoteTransfer] = []
    var runningTransfers = 0
    var transferQueue: [CheckedContinuation<Void, Never>] = []
    /// Local paths downloads in flight will take.
    var reservedDownloads: Set<String> = []

    // Seams: the real sheets, Finder and Trash, replaced by the headless tests.
    var downloadsDirectory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    var reveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    var chooseFiles: (@escaping ([URL]) -> Void) -> Void = { _ in }
    var chooseFolder: (@escaping (URL) -> Void) -> Void = { _ in }
    var confirmDelete: ([String], @escaping (Bool) -> Void) -> Void = { _, done in done(false) }
    /// Names that are taken; `noReplace` says why Replace must not be offered for them.
    var resolveClash: (_ names: [String], _ noReplace: String?, @escaping (RemoteClashChoice) -> Void) -> Void = { _, _, done in done(.skip) }
    var makeLocal: (URL) -> LocalFS = { LocalFS(root: $0) }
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
    }
    required init?(coder: NSCoder) { fatalError() }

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

    var isLocal: Bool { key == RemoteFilesTarget.localKey }
    var hidesHidden: Bool {
        get { controller?.defaults.bool(forKey: Self.hiddenKey) ?? false }
        set { controller?.defaults.set(newValue, forKey: Self.hiddenKey); refilter() }
    }

    // MARK: - Building

    private func build() {
        for (button, symbol, label, action) in [(pinButton, "pin.fill", "Unpin folder", #selector(togglePin(_:))),
                                                (moreButton, "ellipsis", "File actions", #selector(showMore(_:))),
                                                (filterClear, "xmark", "Clear filter", #selector(clearFilter(_:)))] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.target = self
            button.action = action
        }
        pinButton.isHidden = true

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .plain
        outline.backgroundColor = .clear
        outline.rowHeight = FileMetrics.rowHeight
        outline.intercellSpacing = .zero
        outline.indentationPerLevel = 0
        outline.floatsGroupRows = false
        outline.allowsMultipleSelection = true
        outline.allowsTypeSelect = false  // typing filters
        outline.focusRingType = .none
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked(_:))
        outline.doubleAction = #selector(doubleClicked(_:))
        outline.setAccessibilityLabel("Files")
        outline.onKey = { [weak self] in self?.handleKey($0) ?? false }
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.setDraggingSourceOperationMask(.copy, forLocal: true)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        outline.menu = menu
        outline.autoresizingMask = [.width]
        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true

        for label in [messageLabel, hintLabel] {
            label.alignment = .center
            label.isSelectable = false
        }
        messageLabel.font = T.Typography.body.nsFont
        hintLabel.font = T.Typography.rowMeta.nsFont
        retryButton.isBordered = false
        retryButton.wantsLayer = true
        retryButton.target = self
        retryButton.action = #selector(menuRefresh(_:))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        footer.documentView = footerRows
        footer.drawsBackground = false
        footer.hasVerticalScroller = true
        footer.autohidesScrollers = true
        footer.isHidden = true

        filterLabel.font = T.Typography.body.nsFont
        filterLabel.lineBreakMode = .byTruncatingHead
        filterBar.wantsLayer = true
        filterIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Filter")
        filterBar.addSubview(filterIcon)
        filterBar.addSubview(filterLabel)
        filterBar.addSubview(filterClear)
        filterBar.isHidden = true

        for v in [folderIcon, crumbBar, pinButton, moreButton, filterBar, scroll, messageLabel, hintLabel, retryButton, spinner, footer] as [NSView] {
            addSubview(v)
        }
        messageLabel.isHidden = true
        hintLabel.isHidden = true
        retryButton.isHidden = true
        applyColors()
        outline.nextKeyView = moreButton
        moreButton.nextKeyView = outline
    }

    private func applyColors() {
        for button in [pinButton, moreButton, filterClear] { button.contentTintColor = T.Colors.textSecondary.nsColor }
        messageLabel.textColor = T.Colors.textPrimary.nsColor
        hintLabel.textColor = T.Colors.textSecondary.nsColor
        filterLabel.textColor = T.Colors.textPrimary.nsColor
        filterIcon.contentTintColor = T.Colors.textSecondary.nsColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            filterBar.layer?.borderColor = T.Colors.border.nsColor.cgColor
            filterBar.layer?.backgroundColor = T.Colors.rowHover.nsColor.cgColor
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            retryButton.layer?.borderColor = T.Colors.border.nsColor.cgColor
            retryButton.layer?.backgroundColor = T.Colors.rowSelected.nsColor.cgColor
        }
        retryButton.layer?.borderWidth = 1
        retryButton.layer?.cornerRadius = 6
        retryButton.attributedTitle = NSAttributedString(string: "Try Again", attributes: [
            .font: T.Typography.body.nsFont, .foregroundColor: T.Colors.textPrimary.nsColor])
        filterBar.layer?.borderWidth = 1
        filterBar.layer?.cornerRadius = T.Radius.row
    }

    private func themeChanged() {
        applyColors()
        buildCrumbs()
        redraw()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        themeChanged()
    }

    override func layout() {
        super.layout()
        let W = bounds.width, H = bounds.height
        folderIcon.frame = NSRect(x: FileMetrics.firstChevron - 8, y: 11, width: 16, height: 16)
        moreButton.frame = NSRect(x: W - 34, y: 7, width: 24, height: 24)
        pinButton.frame = NSRect(x: W - 60, y: 7, width: 24, height: 24)
        let crumbX = FileMetrics.firstChevron + 17
        crumbBar.frame = NSRect(x: crumbX, y: 7, width: max(0, (pinButton.isHidden ? W - 34 : W - 60) - crumbX - 4), height: 24)
        layoutCrumbs()
        var top = Self.headerHeight
        if !filterBar.isHidden {
            filterBar.frame = NSRect(x: 10, y: top, width: max(0, W - 20), height: Self.filterHeight - 4)
            filterIcon.frame = NSRect(x: 8, y: 6, width: 14, height: 14)
            filterLabel.frame = NSRect(x: 27, y: 5, width: max(0, W - 80), height: 17)
            filterClear.frame = NSRect(x: filterBar.bounds.width - 24, y: 3, width: 20, height: 20)
            top += Self.filterHeight
        }
        let footerHeight = transfers.isEmpty ? 0 : CGFloat(min(transfers.count, 4)) * RemoteTransfer.rowHeight
        scroll.frame = NSRect(x: 0, y: top, width: W, height: max(0, H - top - footerHeight))
        footer.frame = NSRect(x: 0, y: H - footerHeight, width: W, height: footerHeight)
        let textWidth = max(0, W - 48)
        let mh = messageLabel.sizeThatFits(NSSize(width: textWidth, height: 400)).height
        let hh = hintLabel.stringValue.isEmpty ? 0 : hintLabel.sizeThatFits(NSSize(width: textWidth, height: 200)).height
        let y = max(top + 24, top + (H - top) * 0.32)
        messageLabel.frame = NSRect(x: 24, y: y, width: textWidth, height: mh)
        hintLabel.frame = NSRect(x: 24, y: y + mh + 6, width: textWidth, height: hh)
        retryButton.frame = NSRect(x: (W - 96) / 2, y: y + mh + hh + 18, width: 96, height: 24)
        spinner.frame = NSRect(x: (W - 16) / 2, y: y - 26, width: 16, height: 16)
        layoutTransfers()
        let clip = scroll.contentView.bounds.width
        if clip > 0, outline.frame.width != clip {
            outline.tableColumns[0].width = clip
            outline.setFrameSize(NSSize(width: clip, height: outline.frame.height))
            redraw()
        }
    }

    // MARK: - Crumbs

    /// "home > ~ > src" on this Mac, "user@host > ~ > src" over ssh; outside home, from "/".
    private func buildCrumbs() {
        crumbBar.subviews.forEach { $0.removeFromSuperview() }
        crumbs = []
        if let directory {
            var rest = directory
            var base = "/"
            if let home, home != "/", directory == home || directory.hasPrefix(home + "/") {
                // Over ssh the host stays in front: it says which machine.
                crumbs = (isLocal ? [] : [(fileSystem?.displayName ?? "", Self.parent(home))]) + [("~", home)]
                base = home
                rest = String(directory.dropFirst(home.count))
            } else {
                crumbs = [(isLocal ? "/" : fileSystem?.displayName ?? "/", "/")]
            }
            var path = base
            for part in rest.split(separator: "/") {
                path = Self.join(path, String(part))
                crumbs.append((String(part), path))
            }
        } else if !isLocal, let host = fileSystem?.displayName {
            crumbs = [(host, "/")]
        }
        layoutCrumbs()
    }

    private func layoutCrumbs() {
        crumbBar.subviews.forEach { $0.removeFromSuperview() }
        guard !crumbs.isEmpty else { return }
        let font = T.Typography.body.nsFont
        func width(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: font]).width) + 8 }
        let gap: CGFloat = 16
        // Keep the first and as many of the last as fit; the middle becomes "...".
        var shownIndexes = Array(crumbs.indices)
        func total() -> CGFloat { shownIndexes.reduce(0) { $0 + width(crumbs[$1].title) + gap } + (shownIndexes.count < crumbs.count ? width("...") + gap : 0) }
        while total() - gap > crumbBar.bounds.width, shownIndexes.count > 2 { shownIndexes.remove(at: 1) }
        var x: CGFloat = 0
        for (n, i) in shownIndexes.enumerated() {
            var titles = [(crumbs[i].title, i)]
            if n == 1, i > 1 { titles.insert(("...", i - 1), at: 0) }
            for (title, index) in titles {
                if x > 0 {
                    let arrow = FolderMark()
                    arrow.glyph = .chevronRight
                    arrow.frame = NSRect(x: x, y: 4, width: 16, height: 16)
                    crumbBar.addSubview(arrow)
                    x += gap
                }
                let button = NSButton(title: title, target: self, action: #selector(crumbClicked(_:)))
                button.isBordered = false
                button.tag = index
                button.toolTip = crumbs[index].path
                button.lineBreakMode = .byTruncatingMiddle
                let last = index == crumbs.count - 1
                button.attributedTitle = NSAttributedString(string: title, attributes: [
                    .font: font, .foregroundColor: (last ? T.Colors.textPrimary : T.Colors.textSecondary).nsColor])
                let w = min(width(title), max(24, crumbBar.bounds.width - x))
                button.frame = NSRect(x: x, y: 2, width: w, height: 20)
                crumbBar.addSubview(button)
                x += w
            }
        }
    }

    @objc func crumbClicked(_ sender: Any?) {
        guard let i = (sender as? NSButton)?.tag else { return }
        showCrumb(i)
    }
    func showCrumb(_ index: Int) {
        if crumbs.indices.contains(index) { show(directory: crumbs[index].path) }
    }

    // MARK: - Following the focused pane

    func follow(_ context: SidePanelContext) { sync() }

    func setShown(_ shown: Bool) {
        let was = self.shown
        self.shown = shown
        if !shown {
            cancelEdit()
            cancelListings()
            paneID = nil
        } else if !was {
            sync()
        }
    }

    /// Point the tree at the focused terminal pane. A content tab keeps it where it is.
    func sync() {
        guard shown, let controller, let pane = controller.model.selected?.focusedPane else { return }
        if pane.content != nil, key != nil {
            if paneID == nil { reload() }
            return
        }
        let target = controller.filesTarget(pane)
        let paneChanged = pane.id != paneID
        paneID = pane.id
        if pinned, key != nil {
            if paneChanged { reload() }
            return
        }
        if target.key != key {
            adopt(target)
        } else if target.directory != followed, let dir = target.directory {
            followed = dir
            show(directory: dir)
        } else if paneChanged {
            reload()
        }
    }

    private func adopt(_ target: RemoteFilesTarget) {
        reset()
        key = target.key
        makeFileSystem = target.makeFileSystem
        followed = target.directory
        directory = target.isLocal ? target.directory : remembered[target.key]
        if target.isLocal {
            home = NSHomeDirectory()
            reroot()
        } else {
            fileSystem = target.makeFileSystem()
        }
        reload()
    }

    /// Local: a file system rooted at the shown folder, so a delete never follows a link out of it.
    private func reroot() {
        if isLocal, let directory { fileSystem = makeLocal(URL(fileURLWithPath: directory, isDirectory: true)) }
    }

    private func reset() {
        cancelEdit()
        cancelListings()
        key = nil
        fileSystem = nil
        directory = nil
        home = nil
        followed = nil
        notices = [:]
        expanded = []
        roots = []
        gitMarks = [:]
        filter = ""
        filterBar.isHidden = true
        outline.reloadData()
    }

    private func cancelListings() {
        rootTask?.cancel()
        rootTask = nil
        gitTask?.cancel()
        childTasks.values.forEach { $0.cancel() }
        childTasks = [:]
    }

    @objc func togglePin(_ sender: Any?) {
        pinned.toggle()
        pinButton.isHidden = !pinned
        needsLayout = true
        if !pinned { followed = nil; key = nil; sync() }
    }

    /// Back to the pane's own folder.
    @objc func showWorkingFolder(_ sender: Any?) {
        if pinned { togglePin(nil) }
        guard let controller, let pane = controller.model.selected?.focusedPane else { return }
        let target = pane.content == nil ? controller.filesTarget(pane) : nil
        if let dir = target?.directory ?? followed ?? home { show(directory: dir) }
    }

    // MARK: - Listing

    private func showMessage(_ message: String?, hint: String = "", retry: Bool = false, loading: Bool = false) {
        messageLabel.stringValue = message ?? ""
        hintLabel.stringValue = hint
        messageLabel.isHidden = message == nil
        hintLabel.isHidden = message == nil
        retryButton.isHidden = !retry
        if loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        needsLayout = true
    }

    /// List the shown folder again (and the expanded ones); what is on screen stays meanwhile.
    func reload() {
        guard shown, let fs = fileSystem else { return }
        if editing != nil { reloadAfterEdit = true; return }
        cancelListings()
        let wanted = directory
        if wanted == nil || !roots.contains(where: { $0.directory == wanted && $0.kind == .entry }) {
            roots = []
            outline.reloadData()
            showMessage("Loading...", loading: true)
        }
        buildCrumbs()
        let needsHome = home == nil
        rootTask = Task { [weak self] in
            do {
                var login: String?
                if needsHome { login = try await fs.home() }
                try Task.checkCancellation()
                if let login { self?.home = login }
                guard let path = wanted ?? self?.home else { return }
                let list = try await fs.list(path)
                try Task.checkCancellation()
                self?.showRoot(list, at: path)
            } catch {
                guard !Task.isCancelled else { return }
                self?.showFailure(error)
            }
        }
        readGit()
    }

    private func showRoot(_ list: [RemoteEntry], at path: String) {
        guard editing == nil else { reloadAfterEdit = true; return }
        directory = path
        if let key { remembered[key] = path }
        var old: [String: [FileNode]] = [:]
        forEachNode { if $0.isFolder, let c = $0.children { old[$0.path] = c } }
        let selected = Set(selectedNodes.map(\.path))
        roots = nodes(list, in: path)
        for node in roots where node.isFolder { node.children = old[node.path] }
        buildCrumbs()
        outline.reloadData()
        reexpand(roots, refresh: true)
        select(paths: selected)
        updateEmptyState()
    }

    private func updateEmptyState() {
        if !roots.isEmpty, visible(roots).isEmpty {
            if filter.isEmpty {
                showMessage("Only hidden files here", hint: "Choose Show Hidden Files in the ... menu.")
            } else {
                showMessage("No matches for \"\(filter)\"", hint: "Press Escape to clear the filter.")
            }
        } else if roots.isEmpty {
            showMessage("This folder is empty", hint: "Drop files here, or use the ... menu.")
        } else {
            showMessage(nil)
        }
    }

    private func showFailure(_ error: Error) {
        roots = []
        outline.reloadData()
        if case .notConnected(let message) = error as? RemoteFSError {
            showMessage(message, hint: "The connection was lost or never made.", retry: true)
        } else {
            roots = [FileNode(.error(Self.text(error)), directory: directory ?? "")]
            showMessage(nil)
            outline.reloadData()
        }
        buildCrumbs()
    }

    private func nodes(_ list: [RemoteEntry], in folder: String) -> [FileNode] {
        let failures = (notices[folder] ?? []).map { FileNode(.error($0), directory: folder) }
        return failures + sorted(list.filter { $0.name != "." && $0.name != ".." }
            .map { FileNode(.entry, directory: folder, entry: $0) })
    }

    private func loadChildren(of node: FileNode) {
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

    private func showChildren(_ result: Result<[RemoteEntry], Error>, of node: FileNode) {
        guard editing == nil else { reloadAfterEdit = true; return }
        // New nodes replace the old ones below: keep what was selected.
        let selected = Set(selectedNodes.map(\.path))
        switch result {
        case .success(let list):
            var old: [String: [FileNode]] = [:]
            for c in node.children ?? [] where c.isFolder { old[c.path] = c.children }
            let children = nodes(list, in: node.path)
            for c in children where c.isFolder { c.children = old[c.path] }
            node.children = children
        case .failure(let error):
            node.children = [FileNode(.error(Self.text(error)), directory: node.path)]
        }
        outline.reloadItem(node, reloadChildren: true)
        reexpand(node.children ?? [], refresh: true)
        if !selected.isEmpty { select(paths: selected) }
    }

    private func reexpand(_ nodes: [FileNode], refresh: Bool) {
        for node in nodes where node.isFolder && expanded.contains(node.path) {
            let stale = node.children != nil
            outline.expandItem(node)
            // Open the rows already known first, so a selection deeper down survives the new listing.
            if stale { reexpand(node.children ?? [], refresh: false) }
            if stale && refresh { loadChildren(of: node) }
        }
    }

    /// Re-root on `path`.
    func show(directory path: String) {
        guard key != nil else { return }
        cancelEdit()
        notices = [:]
        expanded = []
        roots = []
        filter = ""
        filterBar.isHidden = true
        directory = path
        if let key { remembered[key] = path }
        reroot()
        outline.reloadData()
        reload()
    }

    /// Refresh asked by the user: old failures go too.
    func userRefresh() {
        notices = [:]
        sync()
        reload()
    }

    /// Show the current notices without listing anything.
    func showNotices() {
        for folder in notices.keys {
            let rows = (notices[folder] ?? []).map { FileNode(.error($0), directory: folder) }
            func replace(_ list: [FileNode]) -> [FileNode] {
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
        if !roots.isEmpty { showMessage(nil) }
    }

    func forEachNode(_ body: (FileNode) -> Void) {
        func walk(_ list: [FileNode]) {
            for node in list {
                body(node)
                walk(node.children ?? [])
            }
        }
        walk(roots)
    }

    var selectedNodes: [FileNode] {
        outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? FileNode }.filter { $0.kind == .entry }
    }

    private func select(paths: Set<String>) {
        var rows = IndexSet()
        for row in 0..<outline.numberOfRows {
            if let n = outline.item(atRow: row) as? FileNode, n.kind == .entry, paths.contains(n.path) { rows.insert(row) }
        }
        outline.selectRowIndexes(rows, byExtendingSelection: false)
    }

    // MARK: - Git marks

    private func readGit() {
        gitTask?.cancel()
        guard isLocal, let directory, let backups = controller?.paths.stateDir else { gitMarks = [:]; return }
        var root = directory
        while !FileManager.default.fileExists(atPath: Self.join(root, ".git")) {
            if root == "/" || root.isEmpty { gitMarks = [:]; return }
            root = Self.parent(root)
        }
        let repo = root
        gitTask = Task { [weak self] in
            let changes = try? await ChangesReader(backups: backups.appendingPathComponent("discarded")).read(repo, scope: .workingTree)
            guard !Task.isCancelled, let self else { return }
            var marks: [String: FileChange.Kind] = [:]
            for file in changes?.files ?? [] {
                var path = Self.join(repo, file.path)
                while path.hasSuffix("/") { path.removeLast() }
                marks[path] = file.kind
                // Folders above carry a dot.
                var up = Self.parent(path)
                while up.count > repo.count, marks[up] == nil { marks[up] = .modified; up = Self.parent(up) }
            }
            guard marks != self.gitMarks else { return }
            self.gitMarks = marks
            self.redraw()
        }
    }

    // MARK: - Filtering

    /// What of `list` the filter and "hide hidden files" leave.
    private func visible(_ list: [FileNode]) -> [FileNode] {
        let hide = hidesHidden
        return list.filter { node in
            guard node.kind == .entry else { return filter.isEmpty || node.kind == .draft }
            if hide && node.entry.name.hasPrefix(".") { return false }
            return filter.isEmpty || matches(node)
        }
    }
    // ponytail: only listed folders are searched; a recursive walk would cost a listing per folder over ssh.
    private func matches(_ node: FileNode) -> Bool {
        node.entry.name.localizedCaseInsensitiveContains(filter) || visible(node.children ?? []).contains { $0.kind == .entry }
    }

    func setFilter(_ text: String) {
        guard editing == nil else { return }
        filter = text
        filterBar.isHidden = text.isEmpty
        filterLabel.stringValue = text
        refilter()
    }
    @objc func clearFilter(_ sender: Any?) {
        setFilter("")
        window?.makeFirstResponder(outline)
    }

    private func refilter() {
        let selected = Set(selectedNodes.map(\.path))
        outline.reloadData()
        reexpand(roots, refresh: false)
        if !filter.isEmpty {
            for node in visible(roots) where node.isFolder && node.children != nil
                && visible(node.children ?? []).contains(where: { $0.kind == .entry }) { outline.expandItem(node) }
        }
        select(paths: selected)
        if !filter.isEmpty, selectedNodes.isEmpty {
            for row in 0..<outline.numberOfRows {
                if let n = outline.item(atRow: row) as? FileNode, n.kind == .entry, n.entry.name.localizedCaseInsensitiveContains(filter) {
                    outline.selectRowIndexes([row], byExtendingSelection: false)
                    break
                }
            }
        }
        if rootTask != nil, !roots.isEmpty || filter.isEmpty { updateEmptyState() }
        needsLayout = true
    }

    // MARK: - Actions

    func goUp() {
        guard let directory, directory != "/" else { return }
        show(directory: Self.parent(directory))
    }

    @objc func clicked(_ sender: Any?) {
        guard NSApp.currentEvent?.modifierFlags.intersection([.command, .shift, .control]).isEmpty != false,
              let node = outline.item(atRow: outline.clickedRow) as? FileNode else { return }
        activate(node)
    }
    /// A single click: a folder opens or closes, a file is previewed.
    func activate(_ node: FileNode) {
        guard node.kind == .entry else { return }
        if node.entry.isDirectory {
            if outline.isItemExpanded(node) { outline.collapseItem(node) } else { outline.expandItem(node) }
        } else {
            preview(node)
        }
    }
    /// The real folder a link on this Mac leads to. The tree never opens a link in place.
    private func linkedFolder(_ node: FileNode) -> String? {
        var isDirectory: ObjCBool = false
        guard isLocal, node.entry.isSymlink, FileManager.default.fileExists(atPath: node.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return URL(fileURLWithPath: node.path).resolvingSymlinksInPath().path
    }
    func preview(_ node: FileNode) {
        guard node.kind == .entry, !node.entry.isDirectory, linkedFolder(node) == nil, let fileSystem else { return }
        controller?.openFile(fileSystem, path: node.path, keep: false)
        window?.makeFirstResponder(outline)
    }
    @objc func doubleClicked(_ sender: Any?) {
        if let node = outline.item(atRow: outline.clickedRow) as? FileNode { open(node) }
    }

    /// Double-click or Cmd-Down: a folder becomes the root, a file opens in an editor tab that stays.
    func open(_ node: FileNode) {
        guard node.kind == .entry else { return }
        if node.entry.isDirectory {
            show(directory: node.path)
        } else if let real = linkedFolder(node) {
            show(directory: real)
        } else if let fileSystem {
            controller?.openFile(fileSystem, path: node.path, keep: true)
        }
    }

    var hasKeyFocus: Bool { (window?.firstResponder as? NSView)?.isDescendant(of: self) ?? false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if !isHidden, editing == nil, event.type == .keyDown, hasKeyFocus,
           event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command {
            if event.keyCode == 126 { goUp(); return true }
            if event.keyCode == 125 {
                if let node = selectedNodes.first { open(node) }
                return true
            }
            if event.keyCode == 51 { delete(selectedNodes); return true }
            if event.charactersIgnoringModifiers?.lowercased() == "r" { userRefresh(); return true }
            if event.charactersIgnoringModifiers?.lowercased() == "c", !selectedNodes.isEmpty {
                copyPaths(selectedNodes); return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        switch event.keyCode {
        case 51:
            if !filter.isEmpty { setFilter(String(filter.dropLast())) } else { delete(selectedNodes) }
            return true
        case 117:
            delete(selectedNodes)
            return true
        case 36, 76:
            if selectedNodes.count == 1 { beginEditing(selectedNodes[0]) }
            return true
        case 53:
            if !filter.isEmpty { setFilter("") } else { controller?.focusCurrent() }
            return true
        case 49 where filter.isEmpty:
            if let node = selectedNodes.first { activate(node) }
            return true
        default:
            guard let typed = event.characters, !typed.isEmpty,
                  typed.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control && !(0xF700...0xF8FF).contains($0.value) })
            else { return false }
            setFilter(filter + typed)
            return true
        }
    }

    // MARK: - Inline editing

    func beginEditing(_ node: FileNode) {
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
        // The row's soft pill is the frame; no system text box on top of it.
        (field.currentEditor() as? NSTextView)?.drawsBackground = false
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

    private func endEdit() -> FileNode? {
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

    func removeDraft(_ node: FileNode) {
        roots.removeAll { $0 === node }
        forEachNode { $0.children?.removeAll { $0 === node } }
        outline.reloadData()
        reexpand(roots, refresh: false)
        updateEmptyState()
    }

    /// Insert a new file or folder row in `parent` (nil: the root) and start naming it.
    func insertDraft(in parent: FileNode?, folder isFolder: Bool) {
        guard let folder = parent?.path ?? directory else { return }
        setFilter("")
        var taken: Set<String> = []
        for n in parent?.children ?? roots where n.kind == .entry { taken.insert(n.entry.name) }
        let base = isFolder ? "untitled folder" : "untitled"
        var name = base, i = 1
        while taken.contains(name) { i += 1; name = "\(base) \(i)" }
        let draft = FileNode(.draft, directory: folder, entry: RemoteEntry(
            name: name, isDirectory: isFolder, isSymlink: false, size: 0, modified: nil, permissions: ""))
        showMessage(nil)
        if let parent {
            parent.children = [draft] + (parent.children ?? [])
            outline.reloadItem(parent, reloadChildren: true)
        } else {
            roots.insert(draft, at: 0)
            outline.reloadData()
            reexpand(roots, refresh: false)
        }
        layoutSubtreeIfNeeded()
        beginEditing(draft)
    }

    /// Expand a folder and wait for its listing.
    func expandAndLoad(_ node: FileNode) async {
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

    private func list(_ item: Any?) -> [FileNode] { visible((item as? FileNode).map { $0.children ?? [] } ?? roots) }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { list(item).count }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any { list(item)[index] }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? FileNode else { return false }
        return node.kind == .entry && node.isFolder
    }
    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        expanded.insert(node.path)
        guard node.children == nil else { return }
        node.children = [FileNode(.loading, directory: node.path)]
        loadChildren(of: node)
    }
    func outlineViewItemWillCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        expanded.remove(node.path)
        // A failed listing is tried again on the next expand.
        if node.children?.contains(where: { if case .error = $0.kind { return true } else { return false } }) == true {
            node.children = nil
        }
    }
    func outlineViewItemDidExpand(_ notification: Notification) { redrawChevron(notification) }
    func outlineViewItemDidCollapse(_ notification: Notification) { redrawChevron(notification) }
    private func redrawChevron(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        let row = outline.row(forItem: node)
        guard row >= 0, let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? FileCell else { return }
        cell.style.expanded = outline.isItemExpanded(node)
        cell.needsDisplay = true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { (item as? FileNode)?.isItem ?? false }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let row = FileRowView()
        row.level = outline.level(forItem: item)
        return row
    }

    static let relativeDates: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()
    static let byteCounts: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f
    }()

    private func detail(_ entry: RemoteEntry) -> String {
        let when = entry.modified.map { date in
            Date().timeIntervalSince(date) < 60 ? "now" : Self.relativeDates.localizedString(for: date, relativeTo: Date())
        }
        return [entry.isDirectory ? nil : Self.byteCounts.string(fromByteCount: entry.size), when]
            .compactMap { $0 }.joined(separator: "   ")
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode else { return nil }
        let cell = FileCell()
        let field = NSTextField(labelWithString: "")
        field.font = T.Typography.body.nsFont
        field.textColor = T.Colors.textPrimary.nsColor
        field.lineBreakMode = .byTruncatingMiddle
        field.cell?.usesSingleLineMode = true
        field.focusRingType = .none
        field.drawsBackground = false
        cell.addSubview(field)
        cell.textField = field
        cell.node = node
        cell.style.level = outline.level(forItem: item)
        switch node.kind {
        case .loading:
            field.stringValue = "Loading..."
            field.textColor = T.Colors.textTertiary.nsColor
        case .error(let message):
            field.stringValue = message
            field.textColor = T.Colors.stateFailed.nsColor
            field.lineBreakMode = .byTruncatingTail
            field.toolTip = message
            cell.toolTip = message
        case .entry, .draft:
            field.stringValue = node.entry.name
            cell.style.expanded = outline.isItemExpanded(node)
            if node.kind == .entry {
                cell.style.git = gitMarks[node.path]
                if bounds.width >= Self.detailBreakpoint, !node.entry.isDirectory { cell.style.detail = detail(node.entry) }
                cell.toolTip = [node.entry.name + (node.entry.isSymlink ? " (link)" : ""), detail(node.entry), node.entry.permissions]
                    .filter { !$0.isEmpty }.joined(separator: "\n")
            }
        }
        cell.place()
        return cell
    }

    /// Rebuild the cells in place (colors, git marks, width).
    private func redraw() {
        guard editing == nil, outline.numberOfRows > 0 else { return }
        outline.reloadData(forRowIndexes: IndexSet(0..<outline.numberOfRows), columnIndexes: [0])
    }

    // MARK: - Sorting

    var sortOrder: (key: String, descending: Bool) {
        (controller?.defaults.string(forKey: Self.sortKey) ?? "name", controller?.defaults.bool(forKey: Self.descendingKey) ?? false)
    }

    /// Choosing the current key again turns the order around.
    func sort(by key: String) {
        let now = sortOrder
        controller?.defaults.set(key, forKey: Self.sortKey)
        controller?.defaults.set(now.key == key && !now.descending, forKey: Self.descendingKey)
        cancelEdit()
        func resort(_ list: [FileNode]) -> [FileNode] {
            for n in list { if let c = n.children { n.children = resort(c) } }
            return list.filter { $0.kind != .entry } + sorted(list.filter { $0.kind == .entry })
        }
        roots = resort(roots)
        refilter()
    }

    private func sorted(_ list: [FileNode]) -> [FileNode] {
        let (key, descending) = sortOrder
        return list.sorted { a, b in
            if a.entry.isDirectory != b.entry.isDirectory { return a.entry.isDirectory }
            var order = ComparisonResult.orderedSame
            if key == "size", a.entry.size != b.entry.size {
                order = a.entry.size < b.entry.size ? .orderedAscending : .orderedDescending
            } else if key == "modified" {
                order = (a.entry.modified ?? .distantPast).compare(b.entry.modified ?? .distantPast)
            }
            if order == .orderedSame { order = a.entry.name.localizedStandardCompare(b.entry.name) }
            return order == (descending ? .orderedDescending : .orderedAscending)
        }
    }
}

/// A token-colored glyph as a view: the header's folder and the crumbs' arrows.
final class FolderMark: NSView {
    var glyph = FileGlyph.folderOpen
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { glyph.draw(at: .zero, color: T.Colors.textSecondary.nsColor) }
}
