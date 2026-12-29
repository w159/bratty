import AppKit
import BrattyHooks
import BrattyTokens
import BrattyWorkspace

private typealias T = BrattyTokens

/// One workspace's right sidebar: which tabs, which one is in front, how wide. Saved in defaults.
struct SidePanelState: Codable, Equatable {
    static let defaultWidth = 320.0, minWidth = 260.0
    var shown = false
    var width = defaultWidth
    /// The other tabs are opened with "+".
    var tabs: [SidePanelKind] = [.files]
    var active: SidePanelKind? = .files

    mutating func open(_ kind: SidePanelKind) {
        if !tabs.contains(kind) { tabs.append(kind) }
        active = kind
    }
    mutating func close(_ kind: SidePanelKind) {
        guard let i = tabs.firstIndex(of: kind) else { return }
        tabs.remove(at: i)
        if active == kind { active = tabs.isEmpty ? nil : tabs[min(i, tabs.count - 1)] }
    }
    mutating func closeOthers() {
        tabs = tabs.filter { $0 == active }
    }
    mutating func move(_ kind: SidePanelKind, to index: Int) {
        guard let i = tabs.firstIndex(of: kind) else { return }
        tabs.remove(at: i)
        tabs.insert(kind, at: max(0, min(index, tabs.count)))
    }

    static func key(_ workspaceID: String) -> String { "sidePanel2.\(workspaceID)" }
    static func load(_ defaults: UserDefaults, workspaceID: String) -> SidePanelState {
        func read(_ key: String) -> Self? { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } }
        if let saved = read(key(workspaceID)) { return saved }
        // 1.1.0 opened every tab by itself: that untouched list is not the user's choice.
        guard var old = read("sidePanel.\(workspaceID)") else { return Self() }
        if old.tabs == [.files, .changes, .steps, .session, .terminals, .board] {
            old.tabs = [.files]
            old.active = .files
        }
        return old
    }
    func save(_ defaults: UserDefaults, workspaceID: String) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key(workspaceID))
    }
}

extension SidePanelKind {
    var title: String {
        switch self {
        case .files: "Files"
        case .changes: "Changes"
        case .steps: "Steps"
        case .session: "Session info"
        case .terminals: "Terminals"
        case .board: "Board"
        }
    }
    var symbol: String {
        switch self {
        case .files: "folder"
        case .changes: "arrow.triangle.branch"
        case .steps: "shoeprints.fill"
        case .session: "info.circle"
        case .terminals: "terminal"
        case .board: "pencil"
        }
    }
}

/// One tab: icon and title, accent line on top when active, close on hover or when active.
final class SidePanelTab: FlippedView {
    let kind: SidePanelKind
    var isActive = false { didSet { update() } }
    var onSelect: () -> Void = {}
    var onClose: () -> Void = {}
    /// Dragged to this x (in the strip).
    var onDrag: (CGFloat) -> Void = { _ in }
    var iconOnly = false { didSet { if iconOnly != oldValue { update(); needsLayout = true } } }
    private var hovered = false { didSet { update() } }
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private let accent = ColorView(T.Colors.accent.nsColor)
    private let hairline = ColorView(T.Colors.separator.nsColor)

    init(kind: SidePanelKind) {
        self.kind = kind
        super.init(frame: .zero)
        icon.image = panelSymbol(kind.symbol)
        label.stringValue = kind.title
        label.font = T.Typography.body.nsFont
        label.lineBreakMode = .byTruncatingTail
        closeButton.image = panelSymbol("xmark", size: 10, label: "Close \(kind.title)")
        closeButton.isBordered = false
        closeButton.refusesFirstResponder = true
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        for v in [accent, hairline, icon, label, closeButton] as [NSView] { addSubview(v) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(kind.title)
        update()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The cell's size, not the intrinsic one: that one is a few points short and truncates.
    var idealWidth: CGFloat { ceil(label.cell?.cellSize.width ?? 0) + 60 }

    private func update() {
        accent.isHidden = !isActive
        closeButton.isHidden = iconOnly || !(isActive || hovered)
        label.isHidden = iconOnly
        toolTip = iconOnly ? kind.title : nil
        let color = (isActive ? T.Colors.textPrimary : T.Colors.textSecondary).nsColor
        label.textColor = color
        icon.contentTintColor = color
        closeButton.contentTintColor = T.Colors.textTertiary.nsColor
        setAccessibilityValue(isActive)
    }

    override func layout() {
        super.layout()
        let h = bounds.height, w = bounds.width
        // A fresh color each time: AppKit caches a kept dynamic color, so it misses a theme change.
        accent.color = T.Colors.accent.nsColor
        accent.frame = NSRect(x: 0, y: 0, width: w, height: 1.5)
        hairline.frame = NSRect(x: w - 1, y: 0, width: 1, height: h)
        icon.frame = NSRect(x: 12, y: (h - 16) / 2, width: 16, height: 16)
        let lh = label.intrinsicContentSize.height
        label.frame = NSRect(x: 34, y: (h - lh) / 2, width: max(0, w - 34 - 24), height: lh)
        closeButton.frame = NSRect(x: w - 23, y: (h - 16) / 2, width: 16, height: 16)
    }

    @objc private func closeClicked() { onClose() }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { onSelect() }
    override func mouseDragged(with event: NSEvent) {
        if let superview { onDrag(superview.convert(event.locationInWindow, from: nil).x) }
    }
    override func accessibilityPerformPress() -> Bool { onSelect(); return true }
}

/// The drag line on the panel's leading edge; double click: default width.
final class SidePanelResizer: NSView {
    var onDrag: (CGFloat) -> Void = { _ in }
    var onReset: () -> Void = {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { onReset() } }
    override func mouseDragged(with event: NSEvent) { onDrag(event.locationInWindow.x) }
}

/// The right-hand sidebar: tab strip over the active tab's page.
final class SidePanel: FlippedView {
    static let stripHeight: CGFloat = 30
    weak var controller: BrattyController?
    private(set) var state = SidePanelState()
    private(set) var context: SidePanelContext?
    private(set) var pages: [SidePanelKind: any SidePanelPage] = [:]
    private(set) var tabViews: [SidePanelTab] = []
    private let background = ColorView(T.Colors.sidebarBackground.nsColor)
    private let edge = ColorView(T.Colors.separator.nsColor)
    private let underline = ColorView(T.Colors.separator.nsColor)
    /// Paints over the underline below the active tab, so that tab runs into its page.
    private let opening = ColorView(T.Colors.sidebarBackground.nsColor)
    private let topLine = ColorView(T.Colors.separator.nsColor)
    private let addDot = ColorView(T.Colors.textSecondary.nsColor)
    private let strip = FlippedView()
    private let addButton = NSButton()
    private let moreButton = NSButton()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let resizer = SidePanelResizer()

    init(controller: BrattyController) {
        self.controller = controller
        super.init(frame: .zero)
        for (button, symbol, name, action) in [(addButton, "plus", "Add tab", #selector(showAddMenu)),
                                               (moreButton, "ellipsis", "Sidebar options", #selector(showMoreMenu))] {
            button.image = panelSymbol(symbol, size: 13, label: name)
            if symbol == "ellipsis" {
                button.image = button.image?.withSymbolConfiguration(.init(pointSize: 13, weight: .bold))
            }
            button.toolTip = name
            button.isBordered = false
            button.refusesFirstResponder = true
            button.contentTintColor = T.Colors.textSecondary.nsColor
            button.target = self
            button.action = action
        }
        message.alignment = .center
        message.font = T.Typography.body.nsFont
        message.textColor = T.Colors.textSecondary.nsColor
        strip.wantsLayer = true
        strip.layer?.masksToBounds = true
        addDot.wantsLayer = true
        addDot.layer?.cornerRadius = 2
        for v in [background, topLine, strip, underline, opening, addButton, addDot, moreButton, message, edge, resizer] as [NSView] {
            addSubview(v)
        }
        resizer.onDrag = { [weak self] x in
            guard let self, let superview = self.superview else { return }
            self.setWidth(superview.bounds.width - superview.convert(NSPoint(x: x, y: 0), from: nil).x)
        }
        resizer.onReset = { [weak self] in self?.setWidth(SidePanelState.defaultWidth) }
    }
    required init?(coder: NSCoder) { fatalError() }

    var width: CGFloat { CGFloat(state.width) }

    func setWidth(_ w: CGFloat) {
        change { $0.width = max(SidePanelState.minWidth, Double(w)) }
        superview?.needsLayout = true
    }

    /// Loads the workspace's tabs when it changed, and hands the context to the front page.
    func follow(_ new: SidePanelContext) {
        guard new != context else { return }
        let switched = new.workspaceID != context?.workspaceID
        context = new
        if switched, let defaults = controller?.defaults {
            state = .load(defaults, workspaceID: new.workspaceID)
            rebuild()
            superview?.needsLayout = true
        } else if let kind = state.active {
            pages[kind]?.follow(new)
        }
    }

    func change(_ edit: (inout SidePanelState) -> Void) {
        var next = state
        edit(&next)
        guard next != state else { return }
        let tabsChanged = next.tabs != state.tabs || next.active != state.active
        state = next
        if let defaults = controller?.defaults, let id = context?.workspaceID { state.save(defaults, workspaceID: id) }
        if tabsChanged { rebuild() }
    }

    func stop() {
        for page in pages.values { page.setShown(false) }
        context = nil
    }

    private func rebuild() {
        // Keep the tab views: a drag in progress belongs to one of them.
        var old = Dictionary(uniqueKeysWithValues: tabViews.map { ($0.kind, $0) })
        tabViews = state.tabs.map { kind in
            if let tab = old.removeValue(forKey: kind) { return tab }
            let tab = SidePanelTab(kind: kind)
            tab.onSelect = { [weak self] in self?.change { $0.active = kind } }
            tab.onClose = { [weak self] in self?.change { $0.close(kind) } }
            tab.onDrag = { [weak self] x in
                guard let self else { return }
                let index = self.tabViews.filter { $0.kind != kind && $0.frame.midX < x }.count
                self.change { $0.move(kind, to: index) }
            }
            strip.addSubview(tab)
            return tab
        }
        old.values.forEach { $0.removeFromSuperview() }
        for tab in tabViews { tab.isActive = tab.kind == state.active }

        for (kind, page) in pages where kind != state.active {
            page.view.isHidden = true
            page.setShown(false)
        }
        var text = "No tabs open. Use + to add one."
        if let kind = state.active {
            text = "\(kind.title) is not available yet."
            if pages[kind] == nil, let controller, let make = SidePanelPages.make[kind] {
                let page = make(controller)
                pages[kind] = page
                addSubview(page.view, positioned: .below, relativeTo: edge)
            }
            if let page = pages[kind] {
                page.view.isHidden = false
                page.setShown(true)
                if let context { page.follow(context) }
            }
        }
        message.stringValue = text
        message.isHidden = state.active.map { pages[$0] != nil } ?? false
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height, sh = Self.stripHeight
        background.frame = bounds
        edge.frame = NSRect(x: 0, y: 0, width: 1, height: h)
        resizer.frame = NSRect(x: 0, y: 0, width: 6, height: h)
        let room = max(0, w - 66)
        strip.frame = NSRect(x: 1, y: 0, width: room, height: sh)
        underline.frame = NSRect(x: 0, y: sh - 1, width: w, height: 1)
        let ideal = tabViews.reduce(0) { $0 + $1.idealWidth }
        // Too many tabs for their names: the others become icons, the front one keeps its name.
        let tight = tabViews.reduce(0) { $0 + $1.idealWidth } > room
        let others = CGFloat(tabViews.filter { !$0.isActive }.count)
        let front = tabViews.first { $0.isActive }?.idealWidth ?? 0
        let small = tight ? min(40, max(0, room - min(front, room / 2)) / max(1, others)) : 0
        var x: CGFloat = 0
        opening.isHidden = true
        for tab in tabViews {
            let tw = (!tight ? tab.idealWidth : tab.isActive ? max(0, min(front, room - small * others)) : small).rounded(.down)
            tab.iconOnly = tight && !tab.isActive
            tab.frame = NSRect(x: x, y: 0, width: tw, height: sh - 1)
            tab.needsLayout = true
            if tab.isActive {
                opening.frame = NSRect(x: 1 + x, y: sh - 1, width: max(0, tw - 1), height: 1)
                opening.isHidden = false
            }
            x += tw
        }
        // "+" follows the last tab; "..." stays at the edge.
        addButton.frame = NSRect(x: min(x + 6, w - 58), y: (sh - 22) / 2, width: 22, height: 22)
        addDot.frame = NSRect(x: addButton.frame.maxX - 4, y: addButton.frame.minY + 1, width: 4, height: 4)
        moreButton.frame = NSRect(x: w - 30, y: (sh - 22) / 2, width: 24, height: 22)
        topLine.frame = NSRect(x: 0, y: 0, width: w, height: 1)
        let body = NSRect(x: 1, y: sh, width: max(0, w - 1), height: max(0, h - sh))
        for page in pages.values { page.view.frame = body; page.view.needsLayout = true }
        message.frame = NSRect(x: 24, y: sh + 48, width: max(0, w - 48), height: 60)
    }

    // MARK: menus

    private func item(_ title: String, _ action: Selector, _ value: Any? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = value
        return item
    }

    /// The tabs not open yet, the board apart, then what can be made new.
    func addMenu() -> NSMenu {
        let menu = NSMenu()
        let closed = SidePanelKind.allCases.filter { !state.tabs.contains($0) }
        for group in [closed.filter { $0 != .board }, closed.filter { $0 == .board }] where !group.isEmpty {
            for kind in group {
                let entry = item(kind.title, #selector(openKind(_:)), kind.rawValue)
                entry.image = panelSymbol(kind.symbol)
                menu.addItem(entry)
            }
            menu.addItem(.separator())
        }
        let new = NSMenuItem(title: "New...", action: nil, keyEquivalent: "")
        new.image = panelSymbol("plus")
        let sub = NSMenu()
        for (title, symbol, action) in [("Terminal", "terminal", #selector(newTerminal)),
                                        ("Browser", "globe", #selector(newBrowser)),
                                        ("Note", "note.text", #selector(newNote))] {
            let entry = item(title, action)
            entry.image = panelSymbol(symbol)
            sub.addItem(entry)
        }
        new.submenu = sub
        menu.addItem(new)
        return menu
    }

    func moreMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let index = state.active.flatMap(state.tabs.firstIndex(of:))
        let left = item("Move Tab Left", #selector(moveTabLeft)), right = item("Move Tab Right", #selector(moveTabRight))
        let others = item("Close Other Tabs", #selector(closeOtherTabs))
        left.isEnabled = (index ?? 0) > 0
        right.isEnabled = index.map { $0 < state.tabs.count - 1 } ?? false
        others.isEnabled = index != nil && state.tabs.count > 1
        for entry in [left, right, others, .separator(), item("Hide Right Sidebar", #selector(hidePanel))] { menu.addItem(entry) }
        return menu
    }

    @objc private func showAddMenu() { addMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: addButton.bounds.maxY + 4), in: addButton) }
    @objc private func showMoreMenu() { moreMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: moreButton.bounds.maxY + 4), in: moreButton) }
    @objc private func openKind(_ sender: NSMenuItem) {
        if let kind = (sender.representedObject as? String).flatMap(SidePanelKind.init(rawValue:)) { change { $0.open(kind) } }
    }
    private func moveActive(_ step: Int) {
        change { s in
            if let kind = s.active, let i = s.tabs.firstIndex(of: kind) { s.move(kind, to: i + step) }
        }
    }
    @objc private func moveTabLeft() { moveActive(-1) }
    @objc private func moveTabRight() { moveActive(1) }
    @objc private func closeOtherTabs() { change { $0.closeOthers() } }
    @objc private func hidePanel() { controller?.toggleSidePanel() }

    /// The focused terminal, or behind a content tab the pane it covers.
    private var targetPane: Pane? { controller?.model.selected?.focusedPane }

    @objc private func newTerminal() {
        if let pane = targetPane { controller?.newTab(pane) }
    }
    @objc private func newBrowser() { _ = controller?.openBrowserTab(in: targetPane) }
    /// A new Markdown file in Bratty's notes folder, open in the editor.
    @objc private func newNote() {
        guard let controller else { return }
        let folder = controller.paths.stateDir.appendingPathComponent("notes", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var n = 1
        var file = folder.appendingPathComponent("Note.md")
        while FileManager.default.fileExists(atPath: file.path) {
            n += 1
            file = folder.appendingPathComponent("Note \(n).md")
        }
        guard FileManager.default.createFile(atPath: file.path, contents: Data()) else { return NSSound.beep() }
        controller.openRemoteFile(LocalFS(root: folder), path: file.path)
    }
}

/// Thin outline symbols, one weight for the whole strip.
@MainActor func panelSymbol(_ name: String, size: CGFloat = 12, label: String? = nil) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: label)?
        .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
}

extension BrattyController {
    var sidePanelShown: Bool { sidePanel.map { !$0.isHidden } ?? false }

    /// The toggle at the title bar's trailing end (a titled window's own accessory area).
    var sidePanelButton: ThemedButton? {
        // AppKit raises on the accessories of an untitled window.
        guard window.styleMask.contains(.titled) else { return nil }
        return window.titlebarAccessoryViewControllers.lazy.compactMap { $0.view.subviews.first as? ThemedButton }.first
    }

    func installSidePanelButton() {
        guard window.styleMask.contains(.titled), sidePanelButton == nil else { return }
        let button = ThemedButton(symbol: "sidebar.trailing", label: "Right Sidebar")
        button.target = self
        button.action = #selector(menuToggleSidePanel(_:))
        button.refusesFirstResponder = true
        button.contentTintColor = T.Colors.titlebarIcon.nsColor
        button.frame = NSRect(x: 0, y: 1, width: 26, height: 26)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 34, height: 28))
        // The titlebar stretches the box; equal margins keep the button level with the traffic lights.
        button.autoresizingMask = [.minYMargin, .maxYMargin]
        box.addSubview(button)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = box
        accessory.layoutAttribute = .trailing
        window.addTitlebarAccessoryViewController(accessory)
        button.state = sidePanelShown ? .on : .off
    }

    @objc func menuToggleSidePanel(_ sender: Any?) { toggleSidePanel() }

    public func toggleSidePanel() {
        guard let ws = model.selected else { return }
        var state = SidePanelState.load(defaults, workspaceID: ws.id)
        if let panel = sidePanel, panel.context?.workspaceID == ws.id { state = panel.state }
        state.shown = !sidePanelShown
        sidebarToggledByHand(shown: state.shown)
        state.save(defaults, workspaceID: ws.id)
        // Reload from what was just saved.
        sidePanel?.stop()
        syncSidePanel()
    }

    /// Shows the selected workspace's sidebar (if it was left open) and points it at the focused pane.
    func syncSidePanel() {
        guard let ws = model.selected else { return }
        let current = sidePanel?.context?.workspaceID == ws.id ? sidePanel?.state : nil
        guard (current ?? .load(defaults, workspaceID: ws.id)).shown else {
            if let panel = sidePanel, !panel.isHidden {
                let hadFocus = (stageWindow.firstResponder as? NSView)?.isDescendant(of: panel) ?? false
                panel.stop()
                panel.isHidden = true
                sidePanelMenuItem?.state = .off
                sidePanelButton?.state = .off
                layoutStage()
                if hadFocus { focusCurrent() }
            }
            return
        }
        if sidePanel == nil {
            InspectorPages.register()
            ChangesPage.register()
            BoardPage.register()
            FilesPage.register()
        }
        let panel = sidePanel ?? SidePanel(controller: self)
        sidePanel = panel
        if panel.superview !== stageRoot { stageRoot.addSubview(panel) }
        if panel.isHidden { panel.isHidden = false }
        sidePanelMenuItem?.state = .on
        sidePanelButton?.state = .on
        layoutStage()
        let pane = ws.focusedPane
        // A content tab (editor, browser) keeps the sidebar on the pane it came from.
        if pane?.content != nil, panel.context?.workspaceID == ws.id { return }
        panel.follow(SidePanelContext(
            workspaceID: ws.id, paneID: pane?.id, directory: pane?.cwd,
            ssh: pane.flatMap { $0.content == nil ? SSHSession.destination(foregroundPID: $0.surface.foregroundPID) : nil },
            agentSessionID: pane?.claudeSessionID, agent: pane.flatMap(agent(in:)) ?? .claude,
            transcriptPath: pane.flatMap(sessionFile(of:))))
    }
}
