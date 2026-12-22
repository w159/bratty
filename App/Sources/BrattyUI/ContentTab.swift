import AppKit
import BrattyTerminal

// A tab that is not a terminal. It is an ordinary `Pane` (so the strip, focus, close, reorder and
// move work unchanged) whose `SurfaceView` has no libghostty surface: no shell, no process, and
// every surface call is a no-op. `Pane.content` is what it shows instead.

/// What a content tab shows.
@MainActor protocol PaneContent: AnyObject {
    var title: String { get }
    var toolTip: String { get }
    /// SF Symbol for the tab.
    var icon: String { get }
    var view: NSView { get }
    /// Takes keyboard focus when the tab is selected.
    var focusView: NSView { get }
    var hasUnsavedChanges: Bool { get }
    /// Ask if need be, then say whether the tab may close.
    func canClose(completion: @escaping (Bool) -> Void)
    /// The tab is gone: stop work, delete temporary files.
    func didClose()
}

/// Content that redraws when the theme or the terminal's background changes.
@MainActor protocol ThemedContent {
    func themeChanged(_ background: NSColor?)
}

extension Pane {
    /// What takes keyboard focus for this tab.
    var focusTarget: NSView { content?.focusView ?? surface }
}

extension Workspace {
    var terminalPanes: [Pane] { panes.filter { $0.content == nil } }
}

extension BrattyController {
    /// A new content tab right after `pane`'s shown tab, shown and focused.
    @discardableResult
    func openContentTab(_ content: any PaneContent, in pane: Pane) -> Pane? {
        guard let ws = pane.workspace, let leaf = ws.root.find(pane) else { return nil }
        // Not in `panesByID`: `bratty send` / `wait` can't reach it.
        let tab = Pane(id: UUID().uuidString, surface: SurfaceView(withoutTerminal: ()), content: content)
        let at = (leaf.tabs.firstIndex { $0 === leaf.shownTab } ?? leaf.tabs.count - 1) + 1
        insert(tab, into: leaf, at: at, ws, select: true)
        return tab
    }

    var contentPanes: [Pane] { model.workspaces.flatMap(\.panes).filter { $0.content != nil } }

    func rethemeContentTabs() {
        for pane in contentPanes {
            (pane.content as? any ThemedContent)?.themeChanged(pane.surface.terminalBackground ?? runtime.background)
        }
    }

    /// Ask once before `panes` (about to go) take unsaved changes with them. `proceed` runs only
    /// on "discard".
    func confirmDiscarding(_ panes: [Pane], proceed: @escaping () -> Void) {
        let dirty = panes.compactMap { $0.content?.hasUnsavedChanges == true ? $0.content?.title : nil }
        guard !dirty.isEmpty else { return proceed() }
        confirmDirtyEditors(dirty) { if $0 { proceed() } }
    }

    static func askDiscard(_ names: [String]) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Discard unsaved changes?"
        alert.informativeText = "Unsaved: " + names.joined(separator: ", ")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard")
        alert.alertStyle = .warning
        return alert.runModal() == .alertSecondButtonReturn
    }
}
