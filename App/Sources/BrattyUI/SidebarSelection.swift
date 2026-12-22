import AppKit
import BrattyTokens

// Sidebar selection and closing (Finder conventions): a plain click selects one row, ⌘-click
// toggles a row, ⇧-click selects the range from the anchor. The active workspace (on screen) is
// the last clicked row. The row × (on hover), ⌘W / ⇧⌘W and the row menu close the selection
// when the row is part of it, otherwise just that row; busy panes ask once for all of them.

private typealias T = BrattyTokens

extension BrattyController {
    /// A click on a sidebar row. Control-click is the context menu, not a selection change.
    public func clickRow(_ ws: Workspace, modifiers: NSEvent.ModifierFlags) {
        guard model.workspaces.contains(where: { $0 === ws }) else { return }
        let m = modifiers.intersection([.command, .shift, .control])
        if m.contains(.control) { return }
        let ids = model.visibleWorkspaces.map(\.id)
        var sel = model.isMultiSelection ? model.selection : Set([model.selectedID].compactMap { $0 })
        if m.contains(.shift), let anchor = model.selectionAnchorID ?? model.selectedID,
           let a = ids.firstIndex(of: anchor), let b = ids.firstIndex(of: ws.id) {
            select(ws)
            setSelection(Set(ids[min(a, b)...max(a, b)]), anchor: anchor)
            sidebarEscapeArmed = true
        } else if m.contains(.command) {
            if sel.contains(ws.id) {
                guard sel.count > 1 else { return }  // the last selected row stays selected
                sel.remove(ws.id)
                if ws.id == model.selectedID, let i = ids.firstIndex(of: ws.id),
                   let next = ids[(i + 1)...].first(where: sel.contains) ?? ids[..<i].last(where: sel.contains),
                   let w = model.workspaces.first(where: { $0.id == next }) {
                    select(w)  // the active one moves to the nearest selected row
                }
                setSelection(sel, anchor: model.selectedID)
            } else {
                sel.insert(ws.id)
                select(ws)
                setSelection(sel, anchor: ws.id)
            }
            sidebarEscapeArmed = true
        } else {
            select(ws)
            setSelection([], anchor: ws.id)
        }
    }

    func setSelection(_ ids: Set<String>, anchor: String?) {
        let wasMulti = model.isMultiSelection
        model.selection = ids.count > 1 ? ids : []
        model.selectionAnchorID = anchor
        if model.isMultiSelection || wasMulti {
            let n = model.isMultiSelection ? model.selection.count : 1
            announceSelection(n == 1 ? "1 workspace selected" : "\(n) workspaces selected")
        }
    }

    /// Esc: back to just the active workspace.
    public func clearMultiSelection() {
        guard model.isMultiSelection else { return }
        setSelection([], anchor: model.selectedID)
    }

    private func announceSelection(_ text: String) {
        lastSelectionAnnouncement = text
        NSAccessibility.post(element: window as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Esc right after ⌘/⇧-clicking rows clears the multi-selection (the keyboard stays in the
    /// pane otherwise). Any other key disarms it and goes to the terminal as usual. Esc also
    /// cancels a sidebar drag-to-reorder in progress, whether or not that flag is armed.
    func handleSidebarKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 0x35, model.sidebarDrag != nil, model.sidebarVisible {
            cancelSidebarDrag()
            return true
        }
        guard sidebarEscapeArmed else { return false }
        sidebarEscapeArmed = false
        guard event.keyCode == 0x35, model.isMultiSelection,
              event.modifierFlags.isDisjoint(with: [.command, .shift, .option, .control]),
              !(model.selected?.focusedPane.map(cardShown) ?? false) else { return false }
        clearMultiSelection()
        return true
    }

    /// The Close Pane shortcut (⌘W) with a multi-selection: close the selected workspaces.
    func handleCloseSelectionKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, model.isMultiSelection, let item = closePaneMenuItem,
              !item.keyEquivalent.isEmpty,
              event.charactersIgnoringModifiers == item.keyEquivalent,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == item.keyEquivalentModifierMask
        else { return false }
        menuClosePane(item)
        return true
    }

    /// What closing from `ws`'s row (×, menu) closes: the whole selection when the row is in a
    /// multi-selection, else just that row.
    public func closeTargets(for ws: Workspace) -> [Workspace] {
        model.isMultiSelection && model.selection.contains(ws.id) ? model.selectedWorkspaces : [ws]
    }

    public func closeTitle(count n: Int) -> String { n > 1 ? "Close \(n) Workspaces" : "Close Workspace" }

    /// The row ×: closes the row (or the selection it is part of), asking first if anything runs.
    public func closeFromRow(_ ws: Workspace) {
        requestCloseWorkspaces(closeTargets(for: ws))
    }

    /// Close workspaces; when any pane runs something other than an idle shell, one confirmation
    /// (the ⌘W card, on the visible pane) names each busy workspace and its process.
    public func requestCloseWorkspaces(_ list: [Workspace]) {
        var list = list.filter { w in model.workspaces.contains { $0 === w } }
        // Pinned rows don't close: a multi-close skips them, closing only them beeps.
        if !list.isEmpty, list.allSatisfy(\.pinned) { NSSound.beep() }
        list.removeAll(where: \.pinned)
        guard !list.isEmpty else { return }
        confirmDiscarding(list.flatMap(\.panes)) { [weak self] in self?.closeConfirmedWorkspaces(list) }
    }

    private func closeConfirmedWorkspaces(_ list: [Workspace]) {
        let busy = list.compactMap { w -> (Workspace, String)? in
            w.panes.lazy.compactMap { self.runningProcess($0) }.first.map { (w, $0) }
        }
        guard !busy.isEmpty, let host = model.selected?.focusedPane ?? list[0].focusedPane else {
            closeWorkspaces(list)
            return
        }
        let message: NSAttributedString
        if list.count == 1 {
            message = Self.bold("Close “\(list[0].title)”? ", busy[0].1, " is still running.")
        } else {
            let m = NSMutableAttributedString(attributedString: Self.bold("Close \(list.count) workspaces? ", "", ""))
            for (i, (w, proc)) in busy.enumerated() {
                m.append(Self.bold((i == 0 ? "" : ", ") + "“\(w.title)” is running ", proc, ""))
            }
            m.append(Self.bold(".", "", ""))
            message = m
        }
        let detail = busy.count == 1 ? "Closing terminates the process." : "Closing terminates the processes."
        showCard(host, message: message, detail: detail, confirmTitle: list.count == 1 ? "Close" : "Close \(list.count)",
                 onConfirm: { [weak self] in self?.closeWorkspaces(list) })
    }

    /// Close several workspaces at once. If the active one goes, the next row below that stays
    /// (else the one above) becomes active; closing every workspace leaves a fresh one.
    public func closeWorkspaces(_ list: [Workspace]) {
        let ids = Set(list.map(\.id))
        let all = model.workspaces
        if let sel = model.selectedID, ids.contains(sel), let i = all.firstIndex(where: { $0.id == sel }),
           let next = all[(i + 1)...].first(where: { !ids.contains($0.id) }) ?? all[..<i].last(where: { !ids.contains($0.id) }) {
            select(next)
        }
        for w in list { closeWorkspace(w) }
    }

    /// The row's context menu (Control-click / right-click): nil is a separator.
    public func rowMenu(for ws: Workspace) -> [RowMenuItem?] {
        let targets = closeTargets(for: ws)
        var items: [RowMenuItem?] = [
            RowMenuItem(closeTitle(count: targets.count)) { [weak self] in self?.requestCloseWorkspaces(targets) },
        ]
        if targets.count == 1 { items.append(RowMenuItem("Rename Workspace…") { [weak self] in self?.promptRename(ws) }) }
        items.append(nil)

        var colors: [RowMenuItem?] = [
            RowMenuItem("Default", checked: targets.allSatisfy { !$0.colorChosen && $0.customColor == nil }) { [weak self] in
                self?.clearColor(for: targets)
            },
            nil,
        ]
        func chosen(_ w: Workspace) -> String? { w.colorChosen ? Workspace.hex(w.color) : nil }
        colors.append(RowMenuItem(grid: 3, Self.colorPresets.map { name, hex in
            var item = RowMenuItem(name, checked: targets.allSatisfy { chosen($0) == hex }) { [weak self] in
                self?.setCustomColor(hex, for: targets)
            }
            item.swatch = Workspace.color(hex: hex)
            return item
        }))
        colors.append(nil)
        let presetHexes = Set(Self.colorPresets.map(\.hex))
        colors.append(RowMenuItem("Custom Color…", checked: targets.allSatisfy { chosen($0).map { !presetHexes.contains($0) } ?? false }) { [weak self] in
            self?.pickColor(for: targets)
        })
        items.append(RowMenuItem("Color", children: colors))

        var icons: [RowMenuItem?] = [
            RowMenuItem("Default", checked: targets.allSatisfy { $0.icon == nil }) { [weak self] in
                self?.setIcon(nil, for: targets)
            },
            nil,
        ]
        icons.append(RowMenuItem(grid: 6, Self.rowIcons.map { symbol, name in
            var item = RowMenuItem(name, checked: targets.allSatisfy { $0.icon == symbol }) { [weak self] in
                self?.setIcon(symbol, for: targets)
            }
            item.symbol = symbol
            return item
        }))
        items.append(RowMenuItem("Icon", children: icons))

        let allPinned = targets.allSatisfy(\.pinned)
        items.append(RowMenuItem(allPinned ? "Unpin Workspace" : "Pin Workspace") { [weak self] in
            self?.setPinned(!allPinned, for: targets)
        })

        // Pinned rows are not grouped.
        let groupable = targets.filter { !$0.pinned }
        if !groupable.isEmpty {
            var groups: [RowMenuItem?] = model.groupNames.map { name in
                RowMenuItem(name, checked: groupable.allSatisfy { $0.group == name }) { [weak self] in
                    self?.addToGroup(groupable, name)
                }
            }
            if !groups.isEmpty { groups.append(nil) }
            groups.append(RowMenuItem("New Group…") { [weak self] in
                self?.promptName("New Group", info: "Name the group.", value: "", confirm: "Create") {
                    if self?.addToGroup(groupable, $0) != true { NSSound.beep() }
                }
            })
            items.append(RowMenuItem("Add to Group", children: groups))
            if groupable.contains(where: { $0.group != nil }) {
                items.append(RowMenuItem("Remove from Group") { [weak self] in self?.removeFromGroup(groupable) })
            }
        }
        items.append(nil)
        items.append(RowMenuItem("Clear Status") { [weak self] in self?.clearStatus(for: ws) })
        return items
    }

    /// A group header's context menu.
    func groupMenu(for name: String) -> [RowMenuItem?] {
        [
            RowMenuItem("Rename Group…") { [weak self] in
                self?.promptName("Rename Group", info: "Name the group.", value: name, confirm: "Rename") {
                    if self?.renameGroup(name, to: $0) != true { NSSound.beep() }
                }
            },
            RowMenuItem("Ungroup") { [weak self] in self?.ungroup(name) },
            nil,
            RowMenuItem("Close Group") { [weak self] in self?.closeGroup(name) },
        ]
    }

    // MARK: - Color, pin, groups

    /// The Color menu's base colors.
    static let colorPresets: [(name: String, hex: String)] = [
        ("Blue", "#2F6FDB"), ("Red", "#C9433B"), ("Green", "#2F9E5C"), ("Orange", "#D0782B"), ("Purple", "#8B55C9"),
        ("Yellow", "#B8901F"), ("Pink", "#CC4C82"), ("Teal", "#2A97A6"), ("Gray", "#6B7482"),
    ]

    /// The first presets' hexes: a row saved with one takes today's color of the same name.
    static let legacyPresetHexes: [String: String] = Dictionary(uniqueKeysWithValues: zip(
        ["#0A84FF", "#FF3B30", "#30D158", "#FF9500", "#BF5AF2", "#FFD60A", "#FF375F", "#40C8E0", "#8E8E93"],
        colorPresets.map(\.hex)))

    /// A named accent (clears a custom color).
    public func setAccent(_ accent: Int, for targets: [Workspace]) {
        for w in targets { w.accent = accent; w.customColor = nil; w.colorChosen = true }
        colorsChanged()
    }

    /// A custom "#RRGGBB" color; anything else is rejected.
    @discardableResult
    public func setCustomColor(_ hex: String, for targets: [Workspace]) -> Bool {
        guard Workspace.color(hex: hex) != nil else { return false }
        for w in targets { w.customColor = hex; w.colorChosen = true }
        colorsChanged()
        return true
    }

    /// Back to the automatic look: no custom color, no row fill.
    static let rowIcons: [(symbol: String, name: String)] = [
        ("terminal", "Terminal"), ("folder", "Folder"), ("hammer", "Hammer"), ("wrench.and.screwdriver", "Tools"),
        ("gearshape", "Gear"), ("server.rack", "Server"), ("externaldrive", "Drive"), ("network", "Network"),
        ("globe", "Globe"), ("cloud", "Cloud"), ("lock.shield", "Shield"), ("key", "Key"), ("ladybug", "Bug"),
        ("ant", "Ant"), ("bolt", "Bolt"), ("flame", "Flame"), ("sparkles", "Sparkles"), ("star", "Star"),
        ("heart", "Heart"), ("flag", "Flag"), ("bookmark", "Bookmark"), ("tag", "Tag"), ("doc.text", "Document"),
        ("book", "Book"), ("pencil", "Pencil"), ("paintbrush", "Paintbrush"), ("chart.bar", "Chart"), ("cpu", "Processor"),
        ("shippingbox", "Package"), ("cube", "Cube"), ("leaf", "Leaf"), ("moon", "Moon"), ("sun.max", "Sun"),
        ("bell", "Bell"), ("play", "Play"), ("music.note", "Music"),
    ]

    func setIcon(_ symbol: String?, for targets: [Workspace]) {
        for w in targets { w.icon = symbol }
        scheduleSave()
    }

    func clearColor(for targets: [Workspace]) {
        for w in targets { w.customColor = nil; w.colorChosen = false }
        colorsChanged()
    }

    private func colorsChanged() {
        root.updateHeader()
        refreshPaneChrome()
        scheduleSave()
    }

    /// The standard color panel; each pick applies to `targets` until it closes.
    func pickColor(for targets: [Workspace]) {
        guard !headless, let first = targets.first else { return }
        let panel = NSColorPanel.shared
        panel.setTarget(nil)  // setting the start color must not count as a pick
        panel.setAction(nil)
        panel.showsAlpha = false
        panel.color = first.color
        colorTargets = targets
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        // The panel is shared: once closed, its next user's picks must not recolor these rows.
        NotificationCenter.default.addObserver(self, selector: #selector(colorPanelClosed(_:)),
                                               name: NSWindow.willCloseNotification, object: panel)
        panel.isContinuous = true
        // Above the main window even if another app is in front.
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    @objc func colorPanelChanged(_ panel: NSColorPanel) {
        if let hex = Workspace.hex(panel.color) { setCustomColor(hex, for: colorTargets) }
    }

    @objc func colorPanelClosed(_ note: Notification) {
        NSColorPanel.shared.setTarget(nil)
        NSColorPanel.shared.setAction(nil)
        colorTargets = []
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: note.object)
    }

    /// Pin (to the end of the pinned rows, leaving any group) or unpin (to the top of the others).
    public func setPinned(_ pinned: Bool, for targets: [Workspace]) {
        let ids = Set(targets.filter { $0.pinned != pinned }.map(\.id))
        let moving = model.workspaces.filter { ids.contains($0.id) }
        guard !moving.isEmpty else { return }
        var rest = model.workspaces.filter { !ids.contains($0.id) }
        for w in moving { w.pinned = pinned; w.group = nil }
        rest.insert(contentsOf: moving, at: rest.prefix { $0.pinned }.count)
        model.workspaces = rest
        groupsChanged()
    }

    /// A group name as stored: trimmed, nil when nothing is left.
    static func groupName(_ name: String?) -> String? {
        let t = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? nil : t
    }

    /// Move `targets` (pinned ones excepted) to the end of the group's run, creating the group
    /// where the first of them sits. False for an empty name or nothing to group.
    @discardableResult
    public func addToGroup(_ targets: [Workspace], _ name: String) -> Bool {
        let joining = targets.filter { !$0.pinned }
        guard let name = Self.groupName(name), !joining.isEmpty else { return false }
        for w in joining where w.group != name {
            var all = model.workspaces
            guard let i = all.firstIndex(where: { $0 === w }) else { continue }
            all.remove(at: i)
            var at = i
            if let last = all.lastIndex(where: { $0.group == name }) {
                at = last + 1
            } else if let old = w.group {
                while at < all.count, all[at].group == old { at += 1 }
            }
            w.group = name
            all.insert(w, at: at)
            model.workspaces = all
        }
        groupsChanged()
        return true
    }

    /// Out of the group, to just after its run.
    public func removeFromGroup(_ targets: [Workspace]) {
        for w in targets {
            guard let g = w.group, let i = model.workspaces.firstIndex(where: { $0 === w }) else { continue }
            var all = model.workspaces
            all.remove(at: i)
            let at = all.lastIndex { $0.group == g }.map { max($0 + 1, i) } ?? i
            w.group = nil
            all.insert(w, at: at)
            model.workspaces = all
        }
        groupsChanged()
    }

    public func ungroup(_ name: String) {
        for w in model.workspaces where w.group == name { w.group = nil }
        groupsChanged()
    }

    /// Renaming to another group's name merges the two.
    @discardableResult
    public func renameGroup(_ old: String, to new: String) -> Bool {
        guard let new = Self.groupName(new) else { return false }
        if model.collapsedGroups.remove(old) != nil { model.collapsedGroups.insert(new) }
        for w in model.workspaces where w.group == old { w.group = new }
        groupsChanged()
        return true
    }

    public func closeGroup(_ name: String) {
        requestCloseWorkspaces(model.workspaces.filter { $0.group == name })
    }

    public func toggleGroup(_ name: String) {
        if model.collapsedGroups.remove(name) == nil {
            model.collapsedGroups.insert(name)
            // Collapsing hides every member but the active one, so the others leave the multi-selection.
            let hiding = Set(model.workspaces.filter { $0.group == name && $0.id != model.selectedID }.map(\.id))
            if !model.selection.isDisjoint(with: hiding) {
                setSelection(model.selection.subtracting(hiding), anchor: model.selectedID)
            }
        }
        scheduleSave()
    }

    /// Where every new (unpinned, ungrouped) row goes in: at `index` (nil: the end), moved down past
    /// the pinned rows and past a group's run it would otherwise split.
    func insertWorkspace(_ ws: Workspace, at index: Int? = nil) {
        let all = model.workspaces
        var at = max(index ?? all.count, all.prefix { $0.pinned }.count)
        while at > 0, at < all.count, let g = all[at - 1].group, all[at].group == g { at += 1 }
        model.workspaces.insert(ws, at: at)
    }

    /// Pinned rows first (ungrouped), then every group's members together where its first one is.
    func normalizeWorkspaceOrder() {
        for w in model.workspaces where w.pinned { w.group = nil }
        var out = model.workspaces.filter(\.pinned)
        var placed = Set<String>()
        for w in model.workspaces where !w.pinned {
            guard let g = w.group else { out.append(w); continue }
            if placed.insert(g).inserted { out += model.workspaces.filter { $0.group == g } }
        }
        if !out.elementsEqual(model.workspaces, by: ===) { model.workspaces = out }
    }

    private func groupsChanged() {
        normalizeWorkspaceOrder()
        model.collapsedGroups.formIntersection(model.groupNames)
        scheduleSave()
    }
}

/// One entry of the row (or group header) context menu; `children` makes it a submenu.
public struct RowMenuItem {
    public let title: String
    public var checked = false
    public var enabled = true
    /// A filled circle drawn before the title (the color presets).
    public var swatch: NSColor?
    var symbol: String?
    public var children: [RowMenuItem?]?
    /// Set: the entry is a grid of cells (swatches or symbols) instead of a titled item.
    public var grid: RowMenuGrid?
    public var run: () -> Void = {}

    init(_ title: String, checked: Bool = false, run: @escaping () -> Void) {
        self.title = title; self.checked = checked; self.run = run
    }

    init(_ title: String, children: [RowMenuItem?]) {
        self.title = title; self.children = children
    }

    init(grid columns: Int, _ cells: [RowMenuItem]) {
        title = ""; grid = RowMenuGrid(columns: columns, cells: cells)
    }
}

extension BrattyController: NSMenuItemValidation {
    /// Close titles follow the selection ("Close 3 Workspaces"); Zoom Split's title tracks
    /// whether the selected workspace is currently zoomed.
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let n = model.isMultiSelection ? model.selection.count : 1
        if item.action == #selector(menuCloseWorkspace(_:)) { item.title = closeTitle(count: n) }
        if item.action == #selector(menuClosePane(_:)) {
            item.title = n > 1 ? closeTitle(count: n) : focusedLeafHasTabs ? "Close Tab" : "Close Pane"
        }
        if item.action == #selector(menuToggleSplitZoom(_:)) { item.title = model.selected?.isZoomed == true ? "Unzoom Split" : "Zoom Split" }
        if item.action == #selector(menuOpenInEdge(_:)) || item.action == #selector(menuOpenInEgoLite(_:)) {
            return focusedBrowser?.currentURL != nil
        }
        if item.action == #selector(menuForkSession(_:)) { return model.selected?.focusedPane.flatMap(Self.forkCommand) != nil }
        return true
    }
}
