import AppKit
import BrattyTokens
import SwiftUI
@testable import BrattyUI

// `bratty-apptest --sidebar`: the row × on hover and the Finder-style multi-selection (⌘-click,
// ⇧-click), closing one row, a selection, idle shells and busy panes, headless. Panes run the
// isolated zsh (apptest.sh passes it as BRATTY_PANE_COMMAND); busy rows run `sleep`.

/// Where the row × of `ws` sits (when hovered), in sidebar host coordinates: line 1's trailing
/// slot. (SwiftUI builds no accessibility tree without an assistive client, so this is geometry;
/// clicks and pixels below prove the button is there.)
@MainActor
func closeButtonRect(_ c: BrattyController, _ ws: Workspace) -> NSRect {
    let host = c.root.sidebarHost
    let i = c.model.workspaces.firstIndex { $0 === ws } ?? 0
    let two = ws.showsStateLine
    let h = two ? BrattyTokens.Layout.workspaceRowHeightDouble : BrattyTokens.Layout.workspaceRowHeightSingle
    let s = BrattyTokens.Layout.rowCloseButtonSize
    let center = rowPoint(c, i).y
    let fromTop = (host.isFlipped ? center : host.bounds.height - center) - h / 2 + WorkspaceRow.closeTop(two)
    let y = host.isFlipped ? fromTop : host.bounds.height - fromTop - s
    return NSRect(x: host.bounds.width - WorkspaceRow.closeTrailing - s, y: y, width: s, height: s)
}

/// The sidebar's pixels in `rect` (host coordinates).
@MainActor
func sidebarPixels(_ c: BrattyController, _ rect: NSRect) -> Data? {
    let host = c.root.sidebarHost
    host.layoutSubtreeIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
    host.cacheDisplay(in: rect, to: rep)
    return rep.bitmapData.map { Data(bytes: $0, count: rep.bytesPerRow * rep.pixelsHigh) }
}

/// A SwiftUI view rendered offscreen (never shown) as raw RGBA bytes.
@MainActor
func renderBytes<V: View>(_ view: V, size: NSSize, dark: Bool) -> Data? {
    let v = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    v.frame = NSRect(origin: .zero, size: size)
    let holder = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    holder.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    holder.contentView = v
    v.layoutSubtreeIfNeeded()
    guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return nil }
    v.cacheDisplay(in: v.bounds, to: rep)
    return rep.bitmapData.map { Data(bytes: $0, count: rep.bytesPerRow * rep.pixelsHigh) }
}

/// `--row-shots D`: every row state as the sidebar draws it, D/rows-{dark,light}.png at 2x.
@MainActor
func runRowShots(_ dir: URL) -> Int32 {
    typealias D = Workspace.RowDetail
    func color(_ name: String) -> NSColor {
        Workspace.color(hex: BrattyController.colorPresets.first { $0.name == name }!.hex)!
    }
    func row(_ title: String, _ name: String? = nil, _ detail: D? = nil, state: AgentDisplay = .idle, unread: Int = 0,
             active: Bool = false, hover: Bool = false, pinned: Bool = false, icon: String = "terminal",
             path: Bool = false) -> some View {
        WorkspaceRowContent(title: title, accent: 0, state: state, detail: detail, unread: unread, selected: active,
                            inSelection: active, hover: hover, reduceMotion: true, color: name.map(color), pinned: pinned,
                            tinted: name != nil, icon: icon, pathTitle: path)
    }
    let column = VStack(spacing: BrattyTokens.Layout.rowGap) {
        row("~/Projects/api", path: true)
        row("~/Projects/web", nil, D(text: "~/Projects/web % git status", tone: .tertiary, kind: .input), active: true, path: true)
        row("docs site", "Blue", D(text: "Build finished in 4.2s", tone: .tertiary))
        row("payments API", "Blue", D(text: "npm run dev", tone: .tertiary, kind: .input), active: true)
        row("deploy box", "Red", D(text: "ssh deploy@prod-01", tone: .tertiary, kind: .input), icon: "network")
        row("incident 4821", "Red", D(text: "Root cause is the stale cache key.", tone: .tertiary, kind: .reply), active: true, icon: "sparkles")
        row("design tokens", "Purple", D(text: "npm run lint", tone: .tertiary, kind: .input), hover: true)
        row("billing export", "Yellow", D(text: "342 rows written", tone: .tertiary), active: true)
        row("web dev server", "Green", D(text: "npm run dev", tone: .tertiary, kind: .input), state: .running(nil))
        row("db migration", "Orange", D(text: "Claude: Should I apply the migration?", tone: .needsInput, kind: .question),
            state: .needsInput("apply?"), unread: 2, icon: "sparkles")
        row("release notes", "Teal", D(text: "Changelog is ready for review", tone: .secondary, age: "4m", kind: .reply),
            state: .done(nil), icon: "sparkles")
        row("test suite", "Pink", D(text: "3 tests failed in AuthTests", tone: .secondary, age: "12m", kind: .error),
            state: .failed(nil), icon: "chevron.left.forwardslash.chevron.right")
        row("infra notes", "Gray", pinned: true)
        SidebarGroupLabel(name: "Backend", count: 2, collapsed: false)
        SidebarGroupLabel(name: "Archive", count: 5, collapsed: true)
    }
    .padding(.vertical, 8)
    .frame(width: 248)
    .background(BrattyTokens.Colors.sidebarBackground.color)
    .environment(\.controlActiveState, .key)

    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var failed = false
    for dark in [true, false] {
        let out = dir.appendingPathComponent("rows-\(dark ? "dark" : "light").png")
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let v = NSHostingView(rootView: column)
        let size = v.fittingSize
        v.frame = NSRect(origin: .zero, size: size)
        let holder = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        holder.contentView = v
        v.layoutSubtreeIfNeeded()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        v.cacheDisplay(in: v.bounds, to: rep)
        do { try rep.representation(using: .png, properties: [:])!.write(to: out); print("wrote \(out.path)") }
        catch { print("FAIL  [row-shots] \(error)"); failed = true }
    }
    // The menu's two grids on a menu-like background, Red and hammer chosen.
    for dark in [true, false] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let colors = BrattyController.colorPresets.map { name, hex -> RowMenuItem in
            var item = RowMenuItem(name, checked: name == "Red") {}
            item.swatch = Workspace.color(hex: hex)
            return item
        }
        let icons = BrattyController.rowIcons.map { symbol, name -> RowMenuItem in
            var item = RowMenuItem(name, checked: symbol == "hammer") {}
            item.symbol = symbol
            return item
        }
        for (kind, columns, cells) in [("color", 3, colors), ("icon", 6, icons)] {
            let out = dir.appendingPathComponent("menu-\(kind)-\(dark ? "dark" : "light").png")
            let grid = RowMenuGridView(RowMenuGrid(columns: columns, cells: cells))
            let back = MenuBackground(frame: grid.frame)
            back.addSubview(grid)
            let holder = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: grid.frame.size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            holder.contentView = back
            do { try png2x(back).write(to: out); print("wrote \(out.path)") }
            catch { print("FAIL  [row-shots] \(error)"); failed = true }
        }
    }
    NSApp.appearance = nil
    return failed ? 1 : 0
}

private final class MenuBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

@MainActor
private func png2x(_ v: NSView) -> Data {
    let size = v.bounds.size
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    v.cacheDisplay(in: v.bounds, to: rep)
    return rep.representation(using: .png, properties: [:])!
}

@MainActor
func runSidebar() async -> Int32 {
    let r = Report()
    let c = makeController()
    let w = c.window!
    let host = c.root.sidebarHost
    var activations: [String] = []   // (sections in which the app became active, for a failed check)
    let actObs = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { activations.append(r.section) }
    }
    _ = actObs
    let busyScript = paths.stateDir.appendingPathComponent("busy.sh")
    try? "#!/bin/sh\nexec /bin/sleep 600\n".write(to: busyScript, atomically: true, encoding: .utf8)
    chmod(busyScript.path, 0o755)

    /// Rows titled A, B, C, … (idle shells), `busy` ones running sleep; the first selected.
    func stage(_ titles: [String], busy: Set<String> = []) async -> [Workspace] {
        let old = c.model.workspaces
        var made: [Workspace] = []
        for t in titles {
            let ws = c.newWorkspace(cwd: "/tmp", select: false, program: busy.contains(t) ? busyScript.path : nil)
            ws.customTitle = t
            made.append(ws)
        }
        for o in old { c.closeWorkspace(o) }
        c.model.workspaces = made
        c.select(made[0])
        c.model.hoveredRowID = nil
        _ = await waitFor(10) {
            made.flatMap(\.panes).allSatisfy { p in
                let busyRow = busy.contains(p.workspace?.customTitle ?? "")
                return p.surface.foregroundPID > 0 && (busyRow ? c.runningProcess(p) == "sleep" : c.runningProcess(p) == nil)
            }
        }
        host.layoutSubtreeIfNeeded()
        await sleepMs(200)
        return made
    }
    func idx(_ ws: Workspace) -> Int { c.model.workspaces.firstIndex { $0 === ws } ?? -1 }
    func titles() -> String { c.model.workspaces.map(\.title).joined() }
    /// Point the pointer at row i: a mouse-moved event through the window (the tracking area),
    /// or, when AppKit doesn't route a synthesized move to SwiftUI, the row's onHover state directly.
    var hoverByEvent = false
    func hover(_ ws: Workspace?) async {
        if let ws {
            let p = host.convert(rowPoint(c, idx(ws)), to: nil)
            if let e = NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
                w.sendEvent(e)
            }
            await sleepMs(60)
            if c.model.hoveredRowID == ws.id { hoverByEvent = true } else { c.model.hoveredRowID = ws.id }
        } else {
            c.model.hoveredRowID = nil
        }
        host.layoutSubtreeIfNeeded()
        await sleepMs(150)
    }
    func clickClose(_ ws: Workspace) async -> Bool {
        await hover(ws)
        let f = closeButtonRect(c, ws)
        await click(host, at: NSPoint(x: f.midX, y: f.midY))
        return true
    }
    /// The × is drawn: the slot's pixels differ hovered vs not.
    func xDrawn(_ ws: Workspace) async -> Bool {
        let f = closeButtonRect(c, ws)
        let was = c.model.hoveredRowID
        c.model.hoveredRowID = nil; await sleepMs(120)
        let off = sidebarPixels(c, f)
        c.model.hoveredRowID = was; await sleepMs(120)
        return sidebarPixels(c, f) != off
    }

    // ------------------------------------------------------------- × on hover
    r.section = "sidebar ×"
    var ws = await stage(["A", "B", "C", "D"])
    r.check("rows staged, shells idle", c.model.workspaces.count == 4 && ws.flatMap(\.panes).allSatisfy { c.runningProcess($0) == nil },
            ws.flatMap(\.panes).map { c.runningProcess($0) ?? "-" }.joined(separator: ","))
    await hover(ws[2])
    r.check("hovering a row draws its × in the trailing slot", await xDrawn(ws[2]))
    let fC = closeButtonRect(c, ws[2])
    r.check("…hit target ≥ 20×20pt (rowCloseButtonSize), line 1's trailing 14pt slot centered in it",
            fC.width >= 20 && fC.height >= 20 && abs(fC.midX - (host.bounds.width - 8 - 8 - 7)) < 0.5, "\(fC)")
    r.check("…accessibility label “Close C”, tooltip “Close Workspace (⇧⌘W)”", WorkspaceRow.closeLabel("C") == "Close C"
            && WorkspaceRow.closeHelp(c.closeTitle(count: 1)) == "Close Workspace (⇧⌘W)")
    print("INFO  [sidebar ×] hover from a synthesized mouse-moved event: \(hoverByEvent) (else the row's hover state is set directly)")
    await hover(nil)
    // Not hovered there is no ×: a click on that spot just selects the row.
    // The first click after a model-only un-hover is dropped headless: click twice.
    await click(host, at: NSPoint(x: fC.midX, y: fC.midY))
    await click(host, at: NSPoint(x: fC.midX, y: fC.midY))
    r.check("not hovered, the same spot is the row (click selects C, nothing closes)", c.model.selected === ws[2] && titles() == "ABCD",
            "\(titles()) selected \(c.model.selected?.rowTitle ?? "-") hovered \(c.model.workspaces.first { $0.id == c.model.hoveredRowID }?.rowTitle ?? "-")")
    c.select(ws[0])
    await hover(ws[0])
    r.check("…the selected row shows it too (on the pill)", await xDrawn(ws[0]))
    await hover(nil)
    // Hovered, the trailing slot is only the ×: a Done row with "4m" and a needs-input row with a
    // badge render exactly like an idle row; not hovered they differ.
    let size = NSSize(width: 240, height: BrattyTokens.Layout.workspaceRowHeightDouble)
    for dark in [false, true] {
        func row(_ state: AgentDisplay, age: String?, unread: Int, hover: Bool) -> Data? {
            renderBytes(WorkspaceRowContent(title: "bench", accent: 1, state: state,
                                            detail: .init(text: "RSS table", tone: .secondary, age: age),
                                            unread: unread, selected: false, hover: hover), size: size, dark: dark)
        }
        let idleH = row(.idle, age: nil, unread: 0, hover: true)
        let name = dark ? "dark" : "light"
        r.check("hovered (\(name)): the state glyph and elapsed time give way to the ×",
                idleH != nil && row(.done(nil), age: "4m", unread: 0, hover: true) == idleH)
        r.check("hovered (\(name)): the unread badge too", row(.needsInput(nil), age: nil, unread: 2, hover: true) == idleH)
        r.check("not hovered (\(name)): unchanged (glyph and time drawn)", row(.done(nil), age: "4m", unread: 0, hover: false)
                != row(.idle, age: nil, unread: 0, hover: false))
    }

    // Click × on an idle, non-selected row: only it closes, selection unchanged.
    let selBefore = c.model.selectedID
    r.check("× on a non-selected idle row closes only it", await clickClose(ws[2]) && titles() == "ABD", titles())
    r.check("…selection unchanged", c.model.selectedID == selBefore && c.model.selected === ws[0])
    r.check("…keyboard still in the visible pane", firstResponderPane(c) === ws[0].panes[0], String(describing: w.firstResponder))
    // × on the selected row: the one below becomes active.
    r.check("× on the selected row closes it", await clickClose(ws[0]) && titles() == "BD", titles())
    r.check("…and selects the neighbor below", c.model.selected === ws[1] && firstResponderPane(c) === ws[1].panes[0])
    c.select(ws[3])
    r.check("× on the selected last row selects the one above", await clickClose(ws[3]) && titles() == "B" && c.model.selected === ws[1])
    r.check("× on the only row leaves a fresh workspace (as ⇧⌘W)", await clickClose(ws[1]) && c.model.workspaces.count == 1
            && c.model.selected != nil && c.model.selected !== ws[1])

    // A closed Claude session stays resumable: × never touches its transcript (History lists it).
    ws = await stage(["A", "B"])
    let work = paths.stateDir.appendingPathComponent("work", isDirectory: true)
    try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    PolishFixture.writeHistory(root: c.history.projectsRoot, cwd: work.path)
    let tdir = c.history.projectsRoot.appendingPathComponent("-tmp", isDirectory: true)
    try? FileManager.default.createDirectory(at: tdir, withIntermediateDirectories: true)
    let tpath = tdir.appendingPathComponent("sidebar-x-1.jsonl").path
    try? fixtureJSONL(session: "sidebar-x-1", cwd: "/tmp", turns: [FixtureTurn(prompt: "keep me", reply: "kept")])
        .write(toFile: tpath, atomically: true, encoding: .utf8)
    let tBefore = FileManager.default.contents(atPath: tpath)
    hookEvent(c, ws[1].panes[0], "SessionStart", session: "sidebar-x-1", transcript: tpath, ["source": "startup"])
    _ = await waitFor(2) { ws[1].panes[0].claudeSessionID == "sidebar-x-1" }
    let allJSONL = { (try? FileManager.default.subpathsOfDirectory(atPath: c.history.projectsRoot.path))?.filter { $0.hasSuffix(".jsonl") }.sorted() ?? [] }
    let before = allJSONL()
    _ = await clickClose(ws[1])
    await c.history.refresh()
    _ = await waitFor(10) { c.history.sessions.contains { $0.id == "sidebar-x-1" } }
    r.check("× on a Claude row keeps every transcript byte for byte", titles() == "A" && FileManager.default.contents(atPath: tpath) == tBefore
            && allJSONL() == before, "\(before.count) -> \(allJSONL().count)")
    r.check("…and the closed session is in History (resumable)", c.history.sessions.contains { $0.id == "sidebar-x-1" },
            c.history.sessions.map(\.id).joined(separator: ","))

    // Busy rows ask first, naming the process; clicking × never selects the row first.
    r.section = "sidebar × busy"
    ws = await stage(["A", "B", "C"], busy: ["B"])
    r.check("B runs sleep", c.runningProcess(ws[1].panes[0]) == "sleep", c.runningProcess(ws[1].panes[0]) ?? "nil")
    var selections: [String?] = []
    let watch = Timer.scheduledTimer(withTimeInterval: 0.005, repeats: true) { _ in
        MainActor.assumeIsolated { if selections.last != c.model.selectedID { selections.append(c.model.selectedID) } }
    }
    selections = [c.model.selectedID]
    let shown = ws[0].panes[0]
    r.check("× on a row running a process asks first", await clickClose(ws[1]) && c.cardShown(shown) && titles() == "ABC")
    r.check("…naming the workspace and the process", (shown.view.overlay.card?.message.stringValue ?? "").contains("“B”")
            && (shown.view.overlay.card?.message.stringValue ?? "").contains("sleep"), shown.view.overlay.card?.message.stringValue ?? "")
    r.check("…without selecting the row first", c.model.selected === ws[0] && selections == [ws[0].id], "\(selections)")
    shown.view.overlay.card?.cancel.performClick()
    r.check("Cancel keeps it", !c.cardShown(shown) && titles() == "ABC")
    _ = await clickClose(ws[1])
    shown.view.overlay.card?.confirm.performClick()
    _ = await waitFor(2) { titles() == "AC" }
    r.check("Close closes it (and only it)", titles() == "AC" && c.model.selected === ws[0])
    r.check("…selection never moved", selections == [ws[0].id], "\(selections)")
    watch.invalidate()

    // ------------------------------------------------------------- multi-selection
    r.section = "multi-select"
    ws = await stage(["A", "B", "C", "D", "E"])
    func sel() -> String { c.model.workspaces.filter { c.model.isInSelection($0) }.map(\.title).joined() }
    await click(host, at: rowPoint(c, 2), modifiers: .command)
    r.check("⌘-click adds a row; it becomes the active workspace", sel() == "AC" && c.model.selected === ws[2], sel())
    r.check("…announced to VoiceOver", c.lastSelectionAnnouncement == "2 workspaces selected", c.lastSelectionAnnouncement ?? "nil")
    r.check("Close titles follow the selection", c.closeTitle(count: c.model.selectedWorkspaces.count) == "Close 2 Workspaces"
            && (c.closePaneMenuItem.map { _ = c.validateMenuItem($0); return $0.title } ?? "") == "Close 2 Workspaces")
    await click(host, at: rowPoint(c, 3), modifiers: .command)
    await click(host, at: rowPoint(c, 0), modifiers: .command)
    r.check("⌘-click on a selected row removes it", sel() == "CD" && c.model.selected === ws[3], sel())
    await click(host, at: rowPoint(c, 3), modifiers: .command)
    r.check("…removing the active row moves the active one to the nearest selected", sel() == "C" && c.model.selected === ws[2]
            && !c.model.isMultiSelection, sel())
    await click(host, at: rowPoint(c, 0), modifiers: .shift)
    r.check("⇧-click selects the range from the anchor", sel() == "ABC" && c.model.selected === ws[0], sel())
    await click(host, at: rowPoint(c, 4), modifiers: .shift)
    r.check("…⇧-click again re-ranges from the same anchor", sel() == "CDE" && c.model.selected === ws[4], sel())
    await click(host, at: rowPoint(c, 1))
    r.check("a plain click resets to that one row", sel() == "B" && c.model.selected === ws[1] && !c.model.isMultiSelection,
            sel() + " " + sidebarClickDiagnosis(c, rowPoint(c, 1)))
    r.check("…and its pane has the keyboard", firstResponderPane(c) === ws[1].panes[0])
    // Esc right after ⌘-clicking clears back to the active workspace; later Esc goes to the terminal.
    await click(host, at: rowPoint(c, 3), modifiers: .command)
    r.check("⌘-click again", sel() == "BD", sel() + " " + sidebarClickDiagnosis(c, rowPoint(c, 3)))
    await type("\u{1b}", window: w)
    r.check("Esc clears the multi-selection to the active workspace", sel() == "D" && c.model.selected === ws[3], sel())
    r.check("…announced", c.lastSelectionAnnouncement == "1 workspace selected", c.lastSelectionAnnouncement ?? "nil")

    // Context menu (Control-click / right-click).
    r.section = "row menu"
    let single = c.rowMenu(for: ws[1]).map { $0?.title ?? "—" }
    r.check("row menu: Close, Rename, Color, Pin, Group, Clear Status (no Move to Top / Bottom: drag reorders)",
            single == ["Close Workspace", "Rename Workspace…", "—", "Color", "Icon", "Pin Workspace", "Add to Group", "—", "Clear Status"], "\(single)")
    await click(host, at: rowPoint(c, 0), modifiers: .command)  // D + A
    // (A synthesized Control-click would open the real menu: the click handler is checked directly.)
    c.clickRow(ws[2], modifiers: .control)
    r.check("Control-click doesn't change the selection", sel() == "AD", sel())
    let multiMenu = c.rowMenu(for: ws[3]).map { $0?.title ?? "—" }
    r.check("in a multi-selection: Close 2 Workspaces, no Rename", multiMenu == ["Close 2 Workspaces", "—", "Color", "Icon", "Pin Workspace", "Add to Group", "—", "Clear Status"],
            "\(multiMenu)")
    r.check("…a row outside it gets its own menu", c.rowMenu(for: ws[2]).first??.title == "Close Workspace")

    // × with a multi-selection.
    r.section = "multi-select close"
    ws = await stage(["A", "B", "C", "D", "E"])
    await click(host, at: rowPoint(c, 1), modifiers: .command)
    await click(host, at: rowPoint(c, 3), modifiers: .command)  // A B D, D active
    await hover(ws[2])
    r.check("× on a row outside the selection says Close Workspace; inside, Close 3 Workspaces",
            c.closeTargets(for: ws[2]).count == 1 && c.closeTargets(for: ws[0]).count == 3)
    r.check("× on an unselected row closes only it", await clickClose(ws[2]) && titles() == "ABDE" && sel() == "ABD"
            && c.model.selected === ws[3], "\(titles()) \(sel())")
    r.check("× on a selected row closes the whole selection", await clickClose(ws[0]) && titles() == "E", titles())
    r.check("…the active workspace is the next row that stays", c.model.selected === ws[4] && !c.model.isMultiSelection
            && firstResponderPane(c) === ws[4].panes[0])

    // ⌘W with a multi-selection closes them all; busy ones ask once, together.
    ws = await stage(["A", "B", "C", "D"], busy: ["B", "C"])
    await click(host, at: rowPoint(c, 3), modifiers: .shift)  // A…D
    await click(host, at: rowPoint(c, 3), modifiers: .command)  // A B C, C active
    r.check("selection A B C (C active)", sel() == "ABC" && c.model.selected === ws[2], sel())
    let host2 = ws[2].panes[0]
    await cmd("w", window: w)
    let msg = host2.view.overlay.card?.message.stringValue ?? ""
    r.check("⌘W with busy rows asks once for all of them", c.cardShown(host2) && titles() == "ABCD"
            && c.model.workspaces.flatMap(\.panes).filter { c.cardShown($0) }.count == 1, msg)
    r.check("…“Close 3 workspaces? “B” is running sleep, “C” is running sleep.”",
            msg == "Close 3 workspaces? “B” is running sleep, “C” is running sleep.", msg)
    await type("\u{1b}", window: w)
    r.check("Cancel (Esc) keeps all three", !c.cardShown(host2) && titles() == "ABCD" && sel() == "ABC")
    await cmd("w", window: w)
    await type("\r", window: w)
    _ = await waitFor(3) { titles() == "D" }
    r.check("Close (Enter) closes all three", titles() == "D" && c.model.selected === ws[3] && firstResponderPane(c) === ws[3].panes[0], titles())
    // ⇧⌘W (Close Workspace) the same; all idle: no question.
    ws = await stage(["A", "B", "C"])
    await click(host, at: rowPoint(c, 2), modifiers: .command)
    await cmd("w", shift: true, window: w)
    _ = await waitFor(2) { titles() == "B" }
    r.check("⇧⌘W with an idle multi-selection closes them without asking", titles() == "B" && c.model.selected === ws[1], titles())
    // Plain ⌘W without a multi-selection is still Close Pane.
    if let p = c.split(ws[1].panes[0], .right) {
        _ = await waitFor(5) { p.surface.foregroundPID > 0 && c.runningProcess(p) == nil }
        await cmd("w", window: w)
        _ = await waitFor(2) { ws[1].panes.count == 1 }
        r.check("⌘W without a multi-selection still closes just the pane", ws[1].panes.count == 1 && c.model.workspaces.count == 1)
    }
    // ------------------------------------------------------------- color, pin, groups
    r.section = "sidebar org"
    ws = await stage(["A", "B", "C", "D", "E"])
    func entry(_ w: Workspace, _ title: String) -> RowMenuItem? { c.rowMenu(for: w).compactMap { $0 }.first { $0.title == title } }
    func sub(_ w: Workspace, _ title: String) -> [RowMenuItem] { entry(w, title)?.children?.compactMap { $0 }.flatMap { $0.grid?.cells ?? [$0] } ?? [] }
    func rows() -> String { c.model.sidebarItems.map { if case .row(let w) = $0 { return w.title } else { return "|" } }.joined() }
    func rgb(_ w: Workspace) -> String { Workspace.hex(w.color) ?? "?" }
    let presets = [("Blue", "#2F6FDB"), ("Red", "#C9433B"), ("Green", "#2F9E5C"), ("Orange", "#D0782B"), ("Purple", "#8B55C9"),
                   ("Yellow", "#B8901F"), ("Pink", "#CC4C82"), ("Teal", "#2A97A6"), ("Gray", "#6B7482")]
    r.check("[sidebar-org] the nine preset hexes", BrattyController.colorPresets.map(\.hex) == presets.map(\.1)
            && BrattyController.colorPresets.map(\.name) == presets.map(\.0), "\(BrattyController.colorPresets.map(\.hex))")
    let firstHexes = ["#0A84FF", "#FF3B30", "#30D158", "#FF9500", "#BF5AF2", "#FFD60A", "#FF375F", "#40C8E0", "#8E8E93"]
    let mapped = firstHexes.map { hex -> String in ws[1].customColor = hex; return ws[1].customColor ?? "?" }
    ws[1].customColor = nil
    r.check("[sidebar-org] an old preset hex loads as the new hex of the same name", mapped == presets.map(\.1), "\(mapped)")
    func shape(_ title: String) -> [String] {
        entry(ws[0], title)?.children?.map { item in
            guard let item else { return "—" }
            return item.grid.map { "grid \($0.columns): " + $0.cells.map(\.title).joined(separator: ",") } ?? item.title
        } ?? []
    }
    let colorMenu = shape("Color")
    r.check("[sidebar-org] Color submenu: Default (checked), a 3 x 3 grid of the nine presets, Custom Color…",
            colorMenu == ["Default", "—", "grid 3: " + presets.map(\.0).joined(separator: ","), "—", "Custom Color…"]
            && sub(ws[0], "Color").filter(\.checked).map(\.title) == ["Default"], "\(colorMenu)")
    let iconNames = ["Terminal", "Folder", "Hammer", "Tools", "Gear", "Server", "Drive", "Network", "Globe", "Cloud", "Shield", "Key",
                     "Bug", "Ant", "Bolt", "Flame", "Sparkles", "Star", "Heart", "Flag", "Bookmark", "Tag", "Document", "Book",
                     "Pencil", "Paintbrush", "Chart", "Processor", "Package", "Cube", "Leaf", "Moon", "Sun", "Bell", "Play", "Music"]
    let iconShape = shape("Icon")
    r.check("[sidebar-org] Icon submenu: Default, a 6 x 6 grid of the 36 names",
            iconNames.count == 36 && iconShape == ["Default", "—", "grid 6: " + iconNames.joined(separator: ",")], "\(iconShape)")

    // The AppKit menu built from the same model.
    func gridViews(_ m: NSMenu) -> [RowMenuGridView] {
        m.items.flatMap { i in (i.view as? RowMenuGridView).map { [$0] } ?? i.submenu.map(gridViews) ?? [] }
    }
    func mirrors(_ items: [RowMenuItem?], _ menu: NSMenu) -> Bool {
        menu.items.count == items.count && zip(items, menu.items).allSatisfy { item, ns in
            guard let item else { return ns.isSeparatorItem }
            if item.grid != nil { return ns.view is RowMenuGridView }
            return !ns.isSeparatorItem && ns.view == nil && ns.title == item.title && (ns.state == .on) == item.checked
                && (item.children.map { c in ns.submenu.map { mirrors(c, $0) } ?? false } ?? (ns.submenu == nil))
        }
    }
    let menuModel = c.rowMenu(for: ws[0]), built = RowMenu.nsMenu(menuModel)
    r.check("[sidebar-org] the NSMenu mirrors the model (titles, states, separators, submenus)",
            !built.items.isEmpty && mirrors(menuModel, built), "\(built.items.map(\.title))")
    let sizes = gridViews(built).map(\.intrinsicContentSize)
    r.check("[sidebar-org] one view per grid: 3 x 3 is 110 x 94, 6 x 6 is 200 x 184",
            sizes == [NSSize(width: 110, height: 94), NSSize(width: 200, height: 184)], "\(sizes)")
    let cellButtons = gridViews(built).first?.subviews.compactMap { $0 as? NSButton } ?? []
    cellButtons.first { $0.accessibilityLabel() == "Green" }?.performClick(nil)
    r.check("[sidebar-org] each cell is a named button; clicking Green sets and checks it",
            cellButtons.map { $0.accessibilityLabel() ?? "" } == presets.map(\.0) && cellButtons.first?.toolTip == "Blue"
            && rgb(ws[0]) == "#2F9E5C" && sub(ws[0], "Color").filter(\.checked).map(\.title) == ["Green"], rgb(ws[0]))
    sub(ws[0], "Color").first { $0.title == "Default" }?.run()

    // The right-click overlay: only context clicks are its own.
    func mouse(_ type: NSEvent.EventType, _ mods: NSEvent.ModifierFlags = []) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }
    r.check("[sidebar-org] the overlay takes right-click and Control-click only",
            RowMenuClickView.takes(mouse(.rightMouseDown)) && RowMenuClickView.takes(mouse(.leftMouseDown, .control))
            && !RowMenuClickView.takes(mouse(.leftMouseDown)) && !RowMenuClickView.takes(mouse(.leftMouseDown, .command))
            && !RowMenuClickView.takes(mouse(.leftMouseDragged)) && !RowMenuClickView.takes(mouse(.mouseMoved))
            && !RowMenuClickView.takes(nil))
    func overlays(_ v: NSView) -> [RowMenuClickView] { (v as? RowMenuClickView).map { [$0] } ?? v.subviews.flatMap(overlays) }
    let firstTitles = overlays(host).compactMap { o in mouse(.rightMouseDown).flatMap { o.menu(for: $0) }?.items.first?.title }
        .filter { $0 != "New Project..." }  // the empty space's launcher
    r.check("[sidebar-org] every row has the overlay, and it returns the row menu",
            firstTitles == Array(repeating: "Close Workspace", count: 5), "\(firstTitles)")
    // The launcher: the + button's and the empty space's menu.
    let sshHome = paths.stateDir.appendingPathComponent("launcher-home")
    try? FileManager.default.createDirectory(at: sshHome.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
    try? "Host alpha beta *.x\n".write(to: sshHome.appendingPathComponent(".ssh/config"), atomically: true, encoding: .utf8)
    Launcher.home = sshHome
    AgentTools.found = ["claude": "/x/claude", "pi": "pi"]
    let launcher = c.launcherMenu().compactMap { $0 }
    func kids(_ i: Int) -> [String] { launcher[i].children?.map { $0?.title ?? "-" } ?? [] }
    r.check("[launcher] titles", launcher.map(\.title) == ["New Project...", "New Coding Agent", "New Terminal", "New SSH Host"],
            "\(launcher.map(\.title))")
    r.check("[launcher] installed agents only", kids(1) == ["claude", "pi"], "\(kids(1))")
    r.check("[launcher] config hosts, then Other...", kids(3) == ["alpha", "beta", "-", "Other..."], "\(kids(3))")
    AgentTools.found = [:]
    let none = RowMenu.nsMenu(c.launcherMenu()).items[1].submenu?.items ?? []
    r.check("[launcher] no agent: a disabled None Found", none.map(\.title) == ["None Found"] && none.first?.isEnabled == false)
    let opened = c.model.workspaces.count
    r.check("[launcher] a typed option or control character opens nothing",
            !c.openSSHWorkspace("-oProxyCommand=x") && !c.openSSHWorkspace("a\nb") && c.model.workspaces.count == opened)

    /// What a right-click at `p` (host coordinates) gets, through real hit testing.
    func contextTitle(_ p: NSPoint) -> String? {
        guard let e = NSEvent.mouseEvent(with: .rightMouseDown, location: host.convert(p, to: nil), modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return nil }
        NSApp.postEvent(e, atStart: true)
        guard let got = NSApp.nextEvent(matching: .rightMouseDown, until: Date().addingTimeInterval(1),
                                        inMode: .default, dequeue: true) else { return nil }
        let hit = host.hitTest(host.convert(p, to: host.superview))
        return (hit as? RowMenuClickView)?.menu(for: got)?.items.first?.title
    }
    var below = rowPoint(c, c.model.workspaces.count - 1)
    below.y += host.isFlipped ? 100 : -100
    let onEmpty = contextTitle(below), onRow = contextTitle(rowPoint(c, 0))
    r.check("[launcher] right-click below the rows gets it", onEmpty == "New Project...", onEmpty ?? "nil")
    r.check("[launcher] a row keeps its own menu", onRow == "Close Workspace", onRow ?? "nil")

    let fake = paths.stateDir.appendingPathComponent("fake-shell")
    func probe(_ body: String, timeout: TimeInterval) -> [String: String]? {
        try? ("#!/bin/sh\n" + body + "\n").write(to: fake, atomically: true, encoding: .utf8)
        chmod(fake.path, 0o755)
        return AgentTools.probe(shell: fake.path, timeout: timeout)
    }
    let probed = probe("echo noise; echo /opt/bin/claude; echo 'alias omp=x'; echo pi", timeout: 5)
    r.check("[launcher] the probe reads paths, aliases and functions",
            probed == ["claude": "/opt/bin/claude", "omp": "omp", "pi": "pi"], "\(String(describing: probed))")
    r.check("[launcher] a hung shell times out", probe("exec /bin/sleep 30", timeout: 0.5) == nil)

    r.check("[sidebar-org] menu has Pin Workspace and Add to Group ▸ New Group…",
            entry(ws[0], "Pin Workspace") != nil && sub(ws[0], "Add to Group").map(\.title) == ["New Group…"]
            && entry(ws[0], "Remove from Group") == nil)
    sub(ws[0], "Color").first { $0.title == "Red" }?.run()
    r.check("[sidebar-org] a preset sets its hex and is checked", ws[0].colorChosen && rgb(ws[0]) == "#C9433B"
            && sub(ws[0], "Color").filter(\.checked).map(\.title) == ["Red"], rgb(ws[0]))
    r.check("[sidebar-org] a non-preset hex checks Custom Color…", c.setCustomColor("#123456", for: [ws[0]])
            && rgb(ws[0]) == "#123456" && sub(ws[0], "Color").filter(\.checked).map(\.title) == ["Custom Color…"], rgb(ws[0]))
    r.check("[sidebar-org] a bad hex is rejected", !c.setCustomColor("nope", for: [ws[0]]) && ws[0].customColor == "#123456")
    c.setAccent(4, for: [ws[0]])
    c.setAccent(4, for: [ws[0]])
    r.check("[sidebar-org] a named accent (imports) clears the custom color", ws[0].customColor == nil && ws[0].accent == 4)

    // The row style, as a value, and the glyphs.
    do {
        func differences(_ a: RowStyle, _ b: RowStyle) -> Int {
            [a.fill != b.fill, a.ring != b.ring, a.semibold != b.semibold].filter { $0 }.count
        }
        let on = RowStyle.make(colored: true, selected: true), off = RowStyle.make(colored: true, selected: false)
        r.check("[sidebar-org] colored active and inactive differ in fill, ring and title weight", differences(on, off) == 3
                && on == RowStyle(fill: .gradient, ring: true, shadow: true, semibold: true)
                && off == RowStyle(fill: .tint(0.22), bar: true), "\(on) / \(off)")
        let plainOn = RowStyle.make(colored: false, selected: true), plainOff = RowStyle.make(colored: false, selected: false)
        r.check("[sidebar-org] plain active has a pill, accent ring, bar and semibold title; inactive none",
                plainOn == RowStyle(fill: .pill(0.17), ring: true, bar: true, semibold: true) && plainOff == RowStyle(fill: .clear), "\(plainOn) / \(plainOff)")
        r.check("[sidebar-org] colored hover is 0.34; Increase Contrast borders inactive rows only",
                RowStyle.make(colored: true, selected: false, hover: true).fill == .tint(0.34)
                && RowStyle.make(colored: true, selected: false, increaseContrast: true).border
                && !RowStyle.make(colored: true, selected: true, increaseContrast: true).border)
        let states: [(AgentDisplay, String?)] = [(.idle, nil), (.running(nil), nil), (.needsInput(nil), "questionmark.bubble.fill"),
                                                 (.done(nil), "checkmark.circle.fill"), (.failed(nil), "exclamationmark.triangle.fill")]
        r.check("[sidebar-org] a glyph per state (running is the spinner)", states.allSatisfy { StateGlyph.symbol($0.0) == $0.1 })
        typealias D = Workspace.RowDetail
        let kinds: [(D.Kind, String)] = [(.input, "chevron.right"), (.output, "text.alignleft"), (.reply, "sparkles"),
                                         (.question, "questionmark.circle"), (.error, "exclamationmark.triangle")]
        r.check("[sidebar-org] a line-2 glyph per kind", kinds.allSatisfy { D(text: "x", tone: .secondary, kind: $0.0).glyph == $0.1 })
        r.check("[sidebar-org] line-2 kind follows where the text came from",
                Workspace.kind(ofLine: "~/x % npm run dev", reply: nil, agent: false) == .input
                && Workspace.kind(ofLine: "MARK_42", reply: nil, agent: false) == .output
                && Workspace.kind(ofLine: "100% done", reply: nil, agent: false) == .output
                && Workspace.kind(ofLine: "Fixed.", reply: "Fixed.", agent: true) == .reply
                && Workspace.kind(ofLine: "fix it", reply: nil, agent: true) == .input)
        r.check("[sidebar-org] default icon by agent kind and ssh / mosh in front",
                Workspace.defaultSymbol(agent: .claude, foreground: nil) == "sparkles"
                && Workspace.defaultSymbol(agent: .codex, foreground: nil) == "chevron.left.forwardslash.chevron.right"
                && Workspace.defaultSymbol(agent: nil, foreground: "ssh") == "network"
                && Workspace.defaultSymbol(agent: nil, foreground: "mosh-client") == "network"
                && Workspace.defaultSymbol(agent: nil, foreground: "vim") == "terminal")
    }

    // The color picked from the menu shows on the live row (B: not selected, not hovered, no pill).
    do {
        let rowH = BrattyTokens.Layout.workspaceRowHeightSingle
        func rowRect() -> NSRect {
            NSRect(x: 0, y: rowPoint(c, idx(ws[1])).y - rowH / 2, width: host.bounds.width, height: rowH)
        }
        c.model.hoveredRowID = nil; await sleepMs(200)
        let before = sidebarPixels(c, rowRect())
        // A patch with no chip or text: between the title "B" and the trailing slot.
        func patch() -> Data? {
            let r = rowRect()
            return sidebarPixels(c, NSRect(x: host.bounds.width / 2, y: r.midY - 4, width: 8, height: 8))
        }
        let plain = patch()
        let other = "Blue"
        sub(ws[1], "Color").first { $0.title == other }?.run()
        await sleepMs(200)
        r.check("[sidebar-org] a menu color pick redraws the live row", before != nil && sidebarPixels(c, rowRect()) != before, other)
        r.check("[sidebar-org] a chosen color fills the row", plain != nil && ws[1].colorChosen && patch() != plain, other)
        sub(ws[1], "Color").first { $0.title == "Default" }?.run()
        await sleepMs(200)
        r.check("[sidebar-org] Default restores the untinted row", !ws[1].colorChosen && patch() == plain
                && sub(ws[1], "Color").filter(\.checked).map(\.title) == ["Default"])
        c.setCustomColor("#123456", for: [ws[1]])
        await sleepMs(200)
        r.check("[sidebar-org] a custom color tints too", patch() != plain)
        sub(ws[1], "Color").first { $0.title == "Default" }?.run()
        await sleepMs(200)
        r.check("[sidebar-org] Default clears a custom color and its tint", ws[1].customColor == nil && patch() == plain)

        // The live pixel: close to the color when active, darker when not, never washed out.
        func pixel() -> NSColor? {
            let r = rowRect()
            let at = NSRect(x: host.bounds.width / 2, y: r.midY - 4, width: 8, height: 8)
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: at) else { return nil }
            host.cacheDisplay(in: at, to: rep)
            // The bitmap is in the display's color space (colorAt mislabels it): convert from that.
            guard let raw = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2) else { return nil }
            // The host draws over nothing (the backdrop is behind it): a wash shows as low alpha.
            var v = [raw.redComponent, raw.greenComponent, raw.blueComponent, raw.alphaComponent]
            return NSColor(colorSpace: rep.colorSpace, components: &v, count: 4).usingColorSpace(.sRGB)
        }
        for dark in [false, true] {
            NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for name in ["Blue", "Red", "Yellow"] {
                // Yellow is darkened for white text: what the row should show.
                let base = RowTint.solid(Workspace.color(hex: presets.first { $0.0 == name }!.1)!)
                sub(ws[1], "Color").first { $0.title == name }?.run()
                c.select(ws[1]); await sleepMs(300)
                let on = pixel()
                c.select(ws[0]); await sleepMs(300)
                let off = pixel()
                var ok = false
                if let on, let off {
                    ok = abs(on.redComponent - base.redComponent) < 0.08 && abs(on.greenComponent - base.greenComponent) < 0.08
                        && abs(on.blueComponent - base.blueComponent) < 0.08
                        && on.alphaComponent > 0.95 && off.alphaComponent < 0.4
                }
                r.check("[sidebar-org] \(dark ? "dark" : "light") \(name): active row is the solid color, inactive only a wash of it", ok,
                        "active \(on.flatMap(Workspace.hex) ?? "?") inactive \(off.flatMap(Workspace.hex) ?? "?") alpha \(off?.alphaComponent ?? -1)")
            }
        }
        NSApp.appearance = nil
        sub(ws[1], "Color").first { $0.title == "Default" }?.run()
        c.select(ws[0]); await sleepMs(200)
    }

    entry(ws[2], "Pin Workspace")?.run()
    r.check("[sidebar-org] pin moves the row to the top; menu says Unpin, no group entries",
            titles() == "CABDE" && entry(ws[2], "Unpin Workspace") != nil && entry(ws[2], "Add to Group") == nil, titles())
    c.closeFromRow(ws[2])
    r.check("[sidebar-org] closing a pinned row leaves it", titles() == "CABDE", titles())
    c.moveWorkspace(from: ws[2], by: 1)
    c.moveWorkspace(from: ws[0], by: -1)
    r.check("[sidebar-org] move up/down clamps at the pinned boundary", titles() == "CABDE", titles())
    c.sidebarDragUpdate(ws[3], dropIndex: 0, pointerY: 0)
    c.sidebarDragEnded()
    r.check("[sidebar-org] a drag can't go above a pinned row", titles() == "CDABE", titles())
    c.setPinned(false, for: [ws[2]])
    c.moveWorkspace(from: ws[2], by: 1)
    r.check("[sidebar-org] unpin releases it", !ws[2].pinned && titles() == "DCABE", titles())

    ws = await stage(["A", "B", "C", "D", "E"])
    r.check("[sidebar-org] an empty or blank group name is rejected", !c.addToGroup([ws[0]], "") && !c.addToGroup([ws[0]], "  \n ")
            && c.model.groupNames.isEmpty)
    c.addToGroup([ws[1]], " work ")
    c.addToGroup([ws[3]], "work")
    r.check("[sidebar-org] new group, a second row joins adjacent, header before the run",
            titles() == "ABDCE" && rows() == "A|BDCE" && ws[3].group == "work" && sub(ws[3], "Add to Group").first?.checked == true, rows())
    c.removeFromGroup([ws[1]])
    r.check("[sidebar-org] remove from group moves it after the run", ws[1].group == nil && titles() == "ADBCE" && rows() == "A|DBCE", rows())
    c.addToGroup([ws[2]], "work")
    c.moveWorkspace(from: ws[1], by: -1)
    r.check("[sidebar-org] keyboard move between two members joins the group", ws[1].group == "work" && titles() == "ADBCE", titles())
    c.moveWorkspace(from: ws[2], by: 1)
    r.check("[sidebar-org] …and past the run leaves it", ws[2].group == nil && titles() == "ADBEC", titles())
    // Items: A |work D B E C. Dropping E right after the header joins; D above the header leaves.
    c.sidebarDragUpdate(ws[4], dropIndex: 2, pointerY: 0)
    c.sidebarDragEnded()
    r.check("[sidebar-org] a drop inside a group joins it", ws[4].group == "work" && titles() == "AEDBC", titles())
    c.sidebarDragUpdate(ws[4], dropIndex: 1, pointerY: 0)
    c.sidebarDragEnded()
    r.check("[sidebar-org] a drop above its header leaves it", ws[4].group == nil && titles() == "AEDBC" && rows() == "AE|DBC", rows())
    r.check("[sidebar-org] rename group (blank refused)", c.renameGroup("work", to: "play") && !c.renameGroup("play", to: " ")
            && c.model.groupNames == ["play"])

    c.select(ws[1])
    c.toggleGroup("play")
    r.check("[sidebar-org] collapse hides members but not the selected one", rows() == "AE|BC", rows())
    c.select(ws[0])
    r.check("[sidebar-org] …which hides once another is selected", rows() == "AE|C", rows())
    c.selectRelative(1)
    c.selectRelative(1)
    r.check("[sidebar-org] next workspace skips hidden rows", c.model.selected === ws[2], c.model.selected?.title ?? "-")

    c.setPinned(true, for: [ws[0]])
    c.setCustomColor("#ABCDEF", for: [ws[4]])
    let snap = c.snapshotLayout()
    let back = (try? JSONEncoder().encode(snap)).flatMap { try? JSONDecoder().decode(LayoutFile.self, from: $0) }
    r.check("[sidebar-org] layout round-trips pinned, group, custom color and collapsed groups",
            back == snap && back?.collapsedGroups == ["play"] && back?.workspaces.first?.pinned == true
            && back?.workspaces.first { $0.id == ws[1].id }?.group == "play"
            && back?.workspaces.first { $0.id == ws[4].id }?.customColor == "#ABCDEF"
            && back?.workspaces.first { $0.id == ws[4].id }?.colorChosen == true
            && back?.workspaces.first { $0.id == ws[1].id }?.colorChosen == nil)
    let old = #"{"workspaces":[{"id":"x","accent":2,"root":{"pane":{"id":"p"}}}]}"#
    let decoded = try? JSONDecoder().decode(LayoutFile.self, from: Data(old.utf8))
    r.check("[sidebar-org] a layout without the new keys decodes", decoded?.workspaces.count == 1 && decoded?.collapsedGroups == nil
            && decoded?.workspaces[0].pinned == nil && decoded?.workspaces[0].group == nil && decoded?.workspaces[0].customColor == nil
            && decoded?.workspaces[0].colorChosen == nil)
    c.toggleGroup("play")
    r.check("[sidebar-org] expand restores the members", rows() == "AE|DBC", rows())
    c.ungroup("play")
    r.check("[sidebar-org] ungroup keeps the members", c.model.groupNames.isEmpty && titles() == "AEDBC", titles())
    c.addToGroup([ws[2], ws[4]], "g")
    c.closeGroup("g")
    _ = await waitFor(3) { c.model.workspaces.count == 3 }
    r.check("[sidebar-org] Close Group closes its members", titles() == "ADB", titles())

    // A second pane, to move out into a workspace of its own.
    func splitOff(_ w: Workspace) -> Pane? { c.split(w.panes[0], .right) }
    ws = await stage(["A", "B", "C", "D"])
    c.addToGroup([ws[0], ws[1], ws[2]], "g")
    if let p = splitOff(ws[0]) {
        c.moveTabToNewWorkspace(p)
        let at = c.model.workspaces.firstIndex { $0.panes.contains { $0 === p } }
        r.check("[sidebar-org] Move Tab to New Workspace lands after the group's run, not inside it",
                at == 3 && c.model.workspaces.compactMap(\.group) == ["g", "g", "g"], "at \(at ?? -1) \(rows())")
    }
    ws = await stage(["A", "B", "C"])
    c.setPinned(true, for: [ws[0], ws[1]])
    if let p = splitOff(ws[0]) {
        c.moveTabToNewWorkspace(p)
        let at = c.model.workspaces.firstIndex { $0.panes.contains { $0 === p } }
        r.check("[sidebar-org] Move Tab to New Workspace never lands among pinned rows", at == 2, "at \(at ?? -1)")
    }

    ws = await stage(["A", "B", "C", "D"])
    c.addToGroup([ws[0], ws[1]], "g")
    c.toggleGroup("g")
    c.clickRow(ws[2], modifiers: .command)
    r.check("[sidebar-org] ⌘-click away keeps a selected row of a collapsed group visible",
            c.model.isInSelection(ws[0]) && rows().contains("A")
            && c.model.workspaces.allSatisfy { !c.model.isInSelection($0) || !c.model.isHidden($0) }, rows())
    c.toggleGroup("g")
    c.toggleGroup("g")
    r.check("[sidebar-org] collapsing drops the hidden members from the multi-selection",
            !c.model.isInSelection(ws[0]) && c.model.isHidden(ws[0]), rows())

    ws = await stage(["A", "B"])
    c.setPinned(true, for: [ws[0]])
    let only = ws[0].panes[0]
    c.moveTab(only, to: ws[1])
    r.check("[sidebar-org] moving the only pane out of a pinned workspace is refused",
            titles() == "AB" && ws[0].panes.first === only && ws[1].panes.count == 1, titles())
    if titles() == "AB" {
        c.moveTab(only, splitting: ws[1].panes[0], .right)
        r.check("[sidebar-org] …by a split drop too", titles() == "AB" && ws[0].panes.first === only && ws[1].panes.count == 1, titles())
    }

    ws = await stage(["A", "B", "C"])
    c.setPinned(true, for: [ws[0]])
    _ = await clickClose(ws[0])
    r.check("[sidebar-org] a pinned row survives the row ×", titles() == "ABC", titles())
    entry(ws[0], "Close Workspace")?.run()
    r.check("[sidebar-org] …and the menu's Close", entry(ws[0], "Close Workspace") != nil && titles() == "ABC", titles())
    c.select(ws[0])
    c.menuCloseWorkspace(nil)
    r.check("[sidebar-org] …and the Close Workspace action", titles() == "ABC", titles())
    c.requestCloseWorkspaces(ws)
    _ = await waitFor(3) { titles() == "A" }
    r.check("[sidebar-org] …and a multi-close that includes it", titles() == "A", titles())

    ws = await stage(["A", "B", "C", "D"])
    c.setPinned(true, for: [ws[0]])
    c.addToGroup([ws[1], ws[2]], "g")
    c.setCustomColor("#ABCDEF", for: [ws[3]])
    c.select(ws[3])
    c.toggleGroup("g")
    try? JSONEncoder().encode(c.snapshotLayout()).write(to: paths.layoutFile)
    c.model.workspaces = []
    c.model.collapsedGroups = []
    c.model.selectedID = nil
    let restored = c.restoreLayout()
    let now = c.model.workspaces
    r.check("[sidebar-org] a real restore brings back pinned, group, custom color and collapsed groups",
            restored && now.map(\.id) == ws.map(\.id) && now.map(\.pinned) == [true, false, false, false]
            && now.map(\.group) == [nil, "g", "g", nil] && now.last?.customColor == "#ABCDEF"
            && now.map(\.colorChosen) == [false, false, false, true]
            && c.model.collapsedGroups == ["g"] && rows() == "A|D", rows())

    // Every user close of a pane, on the only pane of a workspace: pinned stays, unpinned goes.
    let closes: [(String, (Pane) -> Void)] = [
        ("tab ×/middle-click/Close Tab", { c.requestCloseTab($0) }),
        ("Close Pane", { _ in c.menuClosePane(nil) }),
        ("a close_surface keybind", { _ = $0.surface.performBindingAction("close_surface") }),
    ]
    for (name, close) in closes {
        for pinned in [true, false] {
            ws = await stage(["A", "B"])
            if pinned { c.setPinned(true, for: [ws[0]]) }
            close(ws[0].panes[0])
            _ = await waitFor(pinned ? 1 : 3) { titles() == "B" }
            r.check("[sidebar-org] \(name) on the last pane \(pinned ? "keeps a pinned" : "removes an unpinned") workspace",
                    titles() == (pinned ? "AB" : "B"), titles())
        }
    }
    ws = await stage(["A", "B"])
    c.setPinned(true, for: [ws[0]])
    if let extra = c.split(ws[0].panes[0], .right) {
        _ = await waitFor(10) { extra.surface.foregroundPID > 0 && c.runningProcess(extra) == nil }
        c.requestClosePane(extra)
    }
    r.check("[sidebar-org] a pinned workspace with two panes still closes one", titles() == "AB" && ws[0].panes.count == 1,
            "\(titles()) panes \(ws[0].panes.count)")
    // The exited shell's pane waits for a key, then ghostty reports the close.
    let last = ws[0].panes[0].surface
    let shell = last.foregroundPID
    _ = last.performBindingAction("text:exit\\x0d")
    _ = await waitFor(10) { kill(shell, 0) != 0 }
    await sleepMs(500)
    if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                  windowNumber: w.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                  isARepeat: false, keyCode: 36) { last.keyDown(with: key) }
    _ = await waitFor(10) { titles() == "B" }
    r.check("[sidebar-org] …and its shell exiting on its own still closes it", titles() == "B", titles())

    // Row look: contrast, icon, cwd title, last line, spinner.
    do {
        // The gradient's top is its lightest stop.
        let low = (BrattyController.colorPresets.map(\.hex) + ["#FFD60A", "#FFFFFF"]).compactMap { hex -> String? in
            let ratio = 1.05 / (RowTint.luminance(RowTint.gradient(Workspace.color(hex: hex)!).top) + 0.05)
            return ratio >= 3.0 ? nil : "\(hex) \(ratio)"
        }
        r.check("[sidebar-org] white on every preset's active fill is at least 3:1", low.isEmpty, "\(low)")
    }

    ws = await stage(["A", "B"])
    let symbols = ["terminal", "folder", "hammer", "wrench.and.screwdriver", "gearshape", "server.rack", "externaldrive",
                   "network", "globe", "cloud", "lock.shield", "key", "ladybug", "ant", "bolt", "flame", "sparkles", "star",
                   "heart", "flag", "bookmark", "tag", "doc.text", "book", "pencil", "paintbrush", "chart.bar", "cpu",
                   "shippingbox", "cube", "leaf", "moon", "sun.max", "bell", "play", "music.note"]
    r.check("[sidebar-org] a row's default icon is terminal", ws[0].symbol == "terminal", ws[0].symbol)
    let icons = sub(ws[0], "Icon")
    r.check("[sidebar-org] the Icon menu lists Default and the symbols in order, Default checked",
            icons.compactMap(\.symbol) == symbols && icons.first?.title == "Default" && icons.filter(\.checked).map(\.title) == ["Default"],
            "\(icons.map(\.title))")
    icons.first { $0.symbol == "hammer" }?.run()
    r.check("[sidebar-org] choosing an icon sets and checks it", ws[0].symbol == "hammer"
            && sub(ws[0], "Icon").filter(\.checked).compactMap(\.symbol) == ["hammer"], ws[0].symbol)
    let iconLayout = c.snapshotLayout()
    try? JSONEncoder().encode(iconLayout).write(to: paths.layoutFile)
    c.model.workspaces = []
    c.model.selectedID = nil
    _ = c.restoreLayout()
    r.check("[sidebar-org] the icon survives a saved layout and restore",
            c.model.workspaces.first?.symbol == "hammer" && c.model.workspaces.last?.icon == nil, c.model.workspaces.first?.symbol ?? "-")
    ws = c.model.workspaces
    ws.first?.icon = "no.such.symbol.x"
    r.check("[sidebar-org] an unknown symbol name falls back to terminal", ws.first?.symbol == "terminal", ws.first?.symbol ?? "-")

    ws = await stage(["A", "B"])
    c.paneDidChangeDirectory(ws[0].panes[0], NSHomeDirectory() + "/bratty-x/proj")
    ws[0].customTitle = nil
    r.check("[sidebar-org] the default row title is the cwd with ~", ws[0].rowTitle == "~/bratty-x/proj", ws[0].rowTitle)
    ws[0].customTitle = "Mine"
    r.check("[sidebar-org] a rename wins over the cwd", ws[0].rowTitle == "Mine", ws[0].rowTitle)

    ws = await stage(["A", "B", "C"])
    let shellPane = ws[1].panes[0]
    _ = shellPane.surface.performBindingAction("text:echo MARK_$((40+2))\\x0d")
    _ = await waitFor(5) { ws[1].sidebarDetail(now: Date())?.text == "MARK_42" }
    r.check("[sidebar-org] line 2 of a shell row is the last screen line",
            ws[1].sidebarDetail(now: Date())?.text == "MARK_42", ws[1].sidebarDetail(now: Date())?.text ?? "-")
    let saved = (try? JSONEncoder().encode(c.snapshotLayout())).map { String(decoding: $0, as: UTF8.self) } ?? ""
    r.check("[sidebar-org] …and is not saved in the layout", shellPane.lastLine == "MARK_42" && !saved.contains("MARK_42"),
            shellPane.lastLine ?? "-")
    _ = shellPane.surface.performBindingAction("text:sleep 4\\x0d")
    let spinning = await waitFor(4) { if case .running = ws[1].rowIndicator { return true }; return false }
    r.check("[sidebar-org] a shell running sleep shows the spinner state", spinning, "\(ws[1].rowIndicator)")
    _ = await waitFor(8) { ws[1].rowIndicator == .idle }
    r.check("[sidebar-org] …which clears when the command ends", spinning && ws[1].rowIndicator == .idle, "\(ws[1].rowIndicator)")
    c.addToGroup([ws[2]], "g")
    c.toggleGroup("g")
    ws[2].panes[0].lastLine = nil
    _ = ws[2].panes[0].surface.performBindingAction("text:echo HIDDEN_$((1+1))\\x0d")
    await sleepMs(2500)
    let unread = ws[2].panes[0].lastLine
    c.toggleGroup("g")
    _ = await waitFor(5) { ws[2].panes[0].lastLine == "HIDDEN_2" }
    r.check("[sidebar-org] a row hidden in a collapsed group is not read until shown",
            unread == nil && ws[2].panes[0].lastLine == "HIDDEN_2", "hidden \(unread ?? "nil"), shown \(ws[2].panes[0].lastLine ?? "nil")")

    r.check("the window stayed off every display, never key", !NSScreen.screens.contains { $0.frame.intersects(w.frame) }
            && !w.isKeyWindow && !NSApp.isActive, "frame \(w.frame) key=\(w.isKeyWindow) appActive=\(NSApp.isActive) activations \(activations)")
    return finish(r, c)
}

/// `--feedback-shots D`: the polish scene with a sidebar multi-selection (⌘-click) and the pointer
/// on a selected row (its ×), and the pointer on a finished reply (the turn band and ⧉ ✎ × pill),
/// light and dark: D/feedback-{light,dark}.png. Rendered offscreen, never shown.
@MainActor
func runFeedbackShots(_ dir: URL) async -> Int32 {
    let c = makeController()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let s = await stagePolishScene(c, fx: paths.stateDir.appendingPathComponent("polish", isDirectory: true))
    // Claude finished the left pane's turn: its reply can be hovered.
    hookEvent(c, s.left, "Stop", session: "polish-1", ["last_assistant_message": "Found it."])
    await sleepMs(300)
    let rows = c.model.workspaces
    if rows.count > 3 { c.clickRow(rows[2], modifiers: .command); c.clickRow(rows[3], modifiers: .command); c.select(s.ws, focusing: s.left); c.setSelection(Set([s.ws.id, rows[2].id, rows[3].id]), anchor: s.ws.id) }
    c.model.hoveredRowID = rows.count > 2 ? rows[2].id : nil
    for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        await sleepMs(1200)
        s.left.hover.readAt = .distantPast
        _ = await c.loadTurns(s.left)
        let m = c.screenMap(s.left, maxAge: 0)
        if let row = m.rows.firstIndex(where: { $0.text.contains("createPartialRefund") }) {
            c.paneMouseMoved(s.left, NSPoint(x: 260, y: s.left.surface.bounds.height - (m.rows[row].top + m.rowHeight / 2)))
        }
        await sleepMs(400)
        c.root.updateHeader()
        c.window.contentView?.needsDisplay = true
        await sleepMs(300)
        let out = dir.appendingPathComponent("feedback-\(dark ? "dark" : "light").png")
        do { try c.snapshotPNG(to: out); print("wrote \(out.path)") } catch { print("snapshot failed: \(error)") }
        print("INFO  turn pill: \(c.hoveredTurn(s.left).map(String.init) ?? "none"), selection \(c.model.selection.count), hovered row \(c.model.hoveredRowID != nil)")
    }
    NSApp.appearance = nil
    c.shutdown()
    return 0
}

/// What a sidebar click at `p` (sidebar host coordinates) would have hit, for a failed click check.
@MainActor
func sidebarClickDiagnosis(_ c: BrattyController, _ p: NSPoint) -> String {
    let host = c.root.sidebarHost
    let inWindow = host.convert(p, to: nil)
    let hit = c.window.contentView?.hitTest(c.window.contentView!.convert(inWindow, from: nil))
    var chain: [String] = []
    var v = hit
    while let cur = v, chain.count < 4 { chain.append(String(describing: type(of: cur))); v = cur.superview }
    func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
    let offsets = scrolls(host).map { "\($0.documentVisibleRect.origin.y)/\($0.frame.height)" }
    return "[hit \(chain.joined(separator: "<")) · scroll \(offsets) · host \(host.frame) · sheet \(c.window.attachedSheet != nil)"
        + " · hover \(c.model.hoveredRowID.flatMap { id in c.model.workspaces.first { $0.id == id }?.title } ?? "-")"
        + String(format: " · press %.0f ms", MouseQueue.lastPressMs) + " · global mods \(NSEvent.modifierFlags.intersection([.command, .shift, .control, .option]).rawValue) · \(MouseQueue.environment)]"
}
