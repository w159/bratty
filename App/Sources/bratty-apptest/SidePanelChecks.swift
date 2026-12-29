import AppKit
@testable import BrattyUI

/// `--side-panel`: the right sidebar's tabs, width, per-workspace memory and layout.
@MainActor
func runSidePanel(shots: URL? = nil) async -> Int32 {
    let r = Report()
    r.section = "side-panel"
    BrattyController.headlessTitled = true
    let c = makeController()
    let suite = "io.github.w159.brattytest.side-panel.\(getpid())"
    c.defaults = UserDefaults(suiteName: suite)!
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    guard let fx = try? PanelFixture.make(c.paths.stateDir) else { r.check("fixture", false); return finish(r, c) }
    let ws = c.newWorkspace(cwd: fx.repo.path)
    ws.panes[0].transcriptPath = fx.transcript.path
    c.root.layoutSubtreeIfNeeded()
    let full = c.root.content.frame.width

    var s = SidePanelState()
    r.check("a new sidebar has Files only", s.tabs == [.files] && s.active == .files)
    for kind in SidePanelKind.allCases { s.open(kind) }
    s.close(.steps)
    s.open(.steps)
    r.check("opening adds a tab in front", s.tabs.last == .steps && s.active == .steps)
    s.move(.steps, to: 0)
    r.check("a tab moves", s.tabs.first == .steps)
    s.close(.steps)
    r.check("closing the front tab picks its neighbour", s.active == .files && !s.tabs.contains(.steps))
    s.closeOthers()
    r.check("close others keeps the front tab", s.tabs == [.files])

    let responder = c.window.firstResponder
    c.toggleSidePanel()
    c.root.layoutSubtreeIfNeeded()
    r.check("opening does not take the keyboard", c.window.firstResponder === responder)
    guard let panel = c.sidePanel, !panel.isHidden else { r.check("the sidebar shows", false); return finish(r, c) }
    r.check("320pt on the trailing side, the terminal narrowed", panel.frame.width == 320
            && abs(panel.frame.maxX - c.root.bounds.width) < 0.5 && abs(c.root.content.frame.width - (full - 320)) < 0.5,
            "\(panel.frame)")
    r.check("only Files is open", panel.tabViews.map(\.kind) == [.files] && panel.state.active == .files)
    panel.change { s in SidePanelKind.allCases.forEach { s.open($0) }; s.active = .files }
    // 1.1.0 opened all six by itself; a list the user made stays.
    let six = #"{"shown":true,"width":300,"tabs":["files","changes","steps","session","terminals","board"],"active":"steps"}"#
    c.defaults.set(Data(six.utf8), forKey: "sidePanel.old")
    c.defaults.set(Data(six.replacingOccurrences(of: #""changes","#, with: "").utf8), forKey: "sidePanel.mine")
    let old = SidePanelState.load(c.defaults, workspaceID: "old"), mine = SidePanelState.load(c.defaults, workspaceID: "mine")
    r.check("the six tabs of 1.1.0 become Files", old.tabs == [.files] && old.active == .files && old.width == 300)
    r.check("a list made by hand stays", mine.tabs.count == 5 && mine.active == .steps)
    panel.setWidth(5000)
    c.root.layoutSubtreeIfNeeded()
    r.check("the terminal keeps 240pt", c.root.content.frame.width >= 239.5, "\(c.root.content.frame)")
    panel.setWidth(420)
    panel.change { $0.open(.board) }
    let saved = SidePanelState.load(c.defaults, workspaceID: ws.id)
    r.check("width and tab are remembered for the workspace", saved.width == 420 && saved.active == .board && saved.shown)
    r.check("another workspace starts closed at the default width",
            SidePanelState.load(c.defaults, workspaceID: "other") == SidePanelState())
    c.toggleSidePanel()
    c.root.layoutSubtreeIfNeeded()
    r.check("hiding gives the terminal its width back", panel.isHidden && abs(c.root.content.frame.width - full) < 0.5)
    c.toggleSidePanel()
    r.check("showing again restores width and tab", c.sidePanel?.width == 420 && c.sidePanel?.state.active == .board)

    r.section = "side-panel menus"
    func run(_ menu: NSMenu, _ title: String) {
        if let i = menu.items.firstIndex(where: { $0.title == title }) { menu.performActionForItem(at: i) }
    }
    panel.change { s in for kind in [SidePanelKind.steps, .session, .terminals] { s.close(kind) } }
    r.check("+ offers what is not open, then New...",
            panel.addMenu().items.filter { !$0.isSeparatorItem }.map(\.title) == ["Steps", "Session info", "Terminals", "New..."],
            "\(panel.addMenu().items.map(\.title))")
    run(panel.addMenu(), "Steps")
    r.check("+ opens a tab", panel.state.active == .steps)
    run(panel.moreMenu(), "Move Tab Left")
    r.check("... moves the tab", panel.state.tabs == [.files, .changes, .steps, .board], "\(panel.state.tabs)")
    run(panel.moreMenu(), "Move Tab Right")
    r.check("... moves it back", panel.state.tabs.last == .steps)
    run(panel.moreMenu(), "Close Other Tabs")
    r.check("... closes the others", panel.state.tabs == [.steps])
    let new = panel.addMenu().items.last?.submenu ?? NSMenu()
    r.check("New... has terminal, browser and note", new.items.map(\.title) == ["Terminal", "Browser", "Note"])
    func tabCount() -> Int { c.model.selected!.panes.count }
    for title in ["Terminal", "Browser", "Note"] {
        let before = tabCount()
        run(new, title)
        r.check("New \(title.lowercased()) opens a tab", await waitFor { tabCount() == before + 1 })
    }
    run(panel.moreMenu(), "Hide Right Sidebar")
    r.check("... hides the sidebar", panel.isHidden)
    if c.window.styleMask.contains(.titled) {
        r.check("the title bar button shows it", c.sidePanelButton?.state == .off)
        c.sidePanelButton?.performClick(nil)
        r.check("and follows its state", !panel.isHidden && c.sidePanelButton?.state == .on)
        c.root.needsLayout = true
        c.root.layoutSubtreeIfNeeded()
        if let button = c.sidePanelButton, let lights = c.root.trafficLightsFrame {
            let mid = button.convert(button.bounds, to: nil).midY
            r.check("level with the traffic lights", abs(mid - lights.midY) < 1, "\(mid) \(lights.midY)")
        }
    } else {
        c.toggleSidePanel()
    }
    panel.change { $0 = SidePanelState(); $0.shown = true }
    c.focus(ws.panes[0])

    await checkPanelPages(r, c, fx)
    if let shots { await shootPanel(c, fx, shots) }
    return finish(r, c)
}
