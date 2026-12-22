import AppKit
import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

// Sidebar reordering: press-and-drag (Sidebar.swift's WorkspaceRow owns the gesture and
// SidebarRowMotion the rows' lift and slide; this file is the model side and the drag geometry)
// and VoiceOver's Move Up / Down. Dragging a row that's part of the current multi-selection moves
// the whole selection, keeping their relative order (`closeTargets`, like ×). The order lives in
// `model.workspaces` itself, so it's part of the saved layout (`scheduleSave`) and ⌘1-⌘8 follow
// it without anything extra.

extension BrattyController {
    /// Move `targets` to position `index` among the workspaces not in `targets`, keeping their
    /// relative order; pinned rows stay above unpinned ones. The moved rows join `group(row, at)`
    /// (`at`: where the unpinned ones landed among the others). Shared by Move Up / Down and drag.
    private func reorderWorkspaces(_ targets: [Workspace], toRestIndex index: Int,
                                   group: (Workspace, [Workspace], Int) -> String?) {
        let ids = Set(targets.map(\.id))
        let moving = model.workspaces.filter { ids.contains($0.id) }  // keeps relative order
        guard !moving.isEmpty else { return }
        let rest = model.workspaces.filter { !ids.contains($0.id) }
        let pins = rest.prefix { $0.pinned }.count
        let pinned = moving.filter(\.pinned), others = moving.filter { !$0.pinned }
        let at = min(max(index, pins), rest.count)
        let groups = others.map { group($0, rest, at) }
        for (w, g) in zip(others, groups) { w.group = g }
        var result = rest
        result.insert(contentsOf: others, at: at)
        result.insert(contentsOf: pinned, at: min(max(index, 0), pins))
        model.workspaces = result
        normalizeWorkspaceOrder()
        model.collapsedGroups.formIntersection(model.groupNames)
        scheduleSave()
    }

    /// The group of a row dropped at `at` among `rest`: between two members, theirs; else its own
    /// while it still touches its run (or is all of it); else none.
    private func neighborGroup(_ w: Workspace, _ rest: [Workspace], _ at: Int) -> String? {
        let above = at > 0 ? rest[at - 1].group : nil
        let below = at < rest.count ? rest[at].group : nil
        if let above, above == below { return above }
        guard let own = w.group else { return nil }
        return above == own || below == own || !rest.contains { $0.group == own } ? own : nil
    }

    /// VoiceOver "Move Up" / "Move Down": one position earlier / later among the rows outside
    /// the selection (past a collapsed group as a whole).
    public func moveWorkspace(from ws: Workspace, by delta: Int) {
        let moving = closeTargets(for: ws)
        guard let firstIndex = model.workspaces.firstIndex(where: { w in moving.contains { $0 === w } }) else { return }
        let ids = Set(moving.map(\.id))
        let rest = model.workspaces.filter { !ids.contains($0.id) }
        var index = model.workspaces[..<firstIndex].filter { !ids.contains($0.id) }.count + delta
        while delta != 0, index > 0, index < rest.count, let g = rest[index].group, rest[index - 1].group == g,
              model.collapsedGroups.contains(g) {
            index += delta > 0 ? 1 : -1
        }
        reorderWorkspaces(moving, toRestIndex: index, group: neighborGroup)
    }

    // MARK: - Drag and drop

    /// A row press-dragged past the click threshold (Sidebar.swift's `WorkspaceRow`), or an
    /// update while it continues: `index` is how many of the other rows and group headers the dragged ones would
    /// land below, `translation` how far the pointer has moved since the press (the lifted rows
    /// follow it). Only a new slot touches `sidebarDrag` (the other rows slide, animated); a move
    /// within the slot updates `sidebarDragPointer` alone.
    public func sidebarDragUpdate(_ ws: Workspace, dropIndex index: Int, pointerY: CGFloat, translation: CGFloat = 0) {
        guard !sidebarDragCancelled else { return }  // Esc ended this gesture's drag for good
        var drag = model.sidebarDrag
        if drag == nil {
            let moving = closeTargets(for: ws)
            guard !moving.isEmpty else { return }
            drag = AppModel.SidebarDrag(ids: moving.map(\.id), grabbedID: ws.id, dropIndex: 0)
        }
        guard var next = drag else { return }
        let ids = Set(next.ids)
        let rest = model.sidebarItems.filter { !ids.contains($0.id) }
        next.dropIndex = min(max(index, 0), rest.count)
        // The slot shown is a legal one: pinned rows stay above the others.
        let moving = model.workspaces.filter { ids.contains($0.id) }
        let pins = model.workspaces.filter { $0.pinned && !ids.contains($0.id) }.count
        if moving.allSatisfy(\.pinned) { next.dropIndex = min(next.dropIndex, pins) }
        else if moving.allSatisfy({ !$0.pinned }) { next.dropIndex = max(next.dropIndex, pins) }
        if next != model.sidebarDrag { withAnimation(reorderAnimation) { model.sidebarDrag = next } }
        model.sidebarDragPointer = AppModel.SidebarDragPointer(y: pointerY, translation: translation)
    }

    /// Mouse up: commit the move where it was last pointing; the dropped rows settle into their
    /// slot from under the pointer (the others are already where the new order puts them).
    public func sidebarDragEnded() {
        guard let drag = model.sidebarDrag else { return }
        withAnimation(reorderAnimation) {
            model.sidebarDrag = nil
            model.sidebarDragPointer = nil
            drop(drag)
        }
    }

    /// Commit a drag: its slot is among the sidebar's items (rows and headers), so the header next
    /// to it says whether the rows landed inside a group or above it.
    private func drop(_ drag: AppModel.SidebarDrag) {
        let ids = Set(drag.ids)
        let items = model.sidebarItems
        let targets = model.workspaces.filter { ids.contains($0.id) }
        // Back in the slot they came from (and already together): nothing moves.
        if let first = items.firstIndex(where: { ids.contains($0.id) }),
           items[..<first].filter({ !ids.contains($0.id) }).count == drag.dropIndex,
           let a = model.workspaces.firstIndex(where: { ids.contains($0.id) }),
           model.workspaces.dropFirst(a).prefix(targets.count).allSatisfy({ ids.contains($0.id) }) { return }
        let restItems = items.filter { !ids.contains($0.id) }
        let slot = min(max(drag.dropIndex, 0), restItems.count)
        let rest = model.workspaces.filter { !ids.contains($0.id) }
        let index: Int
        if slot == restItems.count {
            index = rest.count
        } else {
            switch restItems[slot] {
            case .row(let w): index = rest.firstIndex { $0 === w } ?? rest.count
            case .header(let g, _, _): index = rest.firstIndex { $0.group == g } ?? rest.count
            }
        }
        reorderWorkspaces(targets, toRestIndex: index) { w, rest, at in
            if slot > 0, case .header(let g, _, let collapsed) = restItems[slot - 1], !collapsed { return g }
            if slot < restItems.count, case .header(let g, _, _) = restItems[slot], w.group == g { return nil }
            return neighborGroup(w, rest, at)
        }
    }

    /// Esc: spring it back where it started (and keep it dropped until the next press).
    public func cancelSidebarDrag() {
        withAnimation(reorderAnimation) {
            model.sidebarDrag = nil
            model.sidebarDragPointer = nil
        }
        sidebarDragCancelled = true
    }

    /// Reduce Motion: rows jump instead of sliding (the lifted ones still follow the pointer).
    private var reorderAnimation: Animation? { T.Motion.reduceMotion ? nil : T.Motion.reorder }

    /// Near the top or bottom of the visible rows while dragging, nudge the list toward that end
    /// (only while a drag is in progress: no polling otherwise).
    public func sidebarAutoScroll(proxy: ScrollViewProxy, viewportHeight: CGFloat) {
        guard let pointer = model.sidebarDragPointer, viewportHeight > 0 else { return }
        let margin: CGFloat = 28
        let items = model.sidebarItems
        if pointer.y < margin, let first = items.first {
            proxy.scrollTo(first.id, anchor: .top)
        } else if pointer.y > viewportHeight - margin, let last = items.last {
            proxy.scrollTo(last.id, anchor: .bottom)
        }
    }
}

/// The rows' geometry during a drag, from their laid-out frames (`sidebarRowsSpace`, drag offsets
/// not included): which slot the dragged rows are over, and how far each row is shifted to show
/// it. The rows being dragged travel as one block (a multi-selection closes up behind the grabbed
/// row) that follows the pointer; the others make room for it at the drop slot.
struct SidebarDragGeometry {
    let order: [String]
    let moving: Set<String>
    let frames: [String: CGRect]
    var gap: CGFloat = T.Layout.rowGap

    private var rest: [String] { order.filter { !moving.contains($0) } }
    private var block: [String] { order.filter { moving.contains($0) } }
    private func step(_ id: String) -> CGFloat { (frames[id]?.height ?? 0) + gap }
    private var top: CGFloat { order.compactMap { frames[$0]?.minY }.min() ?? 0 }

    /// Where `id` sits inside the block (its distance from the block's top).
    private func blockOffset(_ id: String) -> CGFloat {
        var y: CGFloat = 0
        for b in block { if b == id { break }; y += step(b) }
        return y
    }

    /// The slot (`0...rest.count`) whose top is nearest the dragged block's top: a neighbor makes
    /// room once the block has moved halfway over it.
    func dropIndex(grabbed: String, translation: CGFloat) -> Int {
        guard let f = frames[grabbed] else { return 0 }
        let blockTop = f.minY + translation - blockOffset(grabbed)
        var y = top, d = 0
        for id in rest {
            guard blockTop > y + step(id) / 2 else { break }
            y += step(id)
            d += 1
        }
        return d
    }

    /// Each row's vertical shift with the block at `dropIndex` (the lifted rows' before the live
    /// pointer translation is added).
    func offsets(grabbed: String, dropIndex: Int) -> [String: CGFloat] {
        var out: [String: CGFloat] = [:]
        let extent = block.reduce(0) { $0 + step($1) }
        var y = top
        for (k, id) in rest.enumerated() {
            if k == dropIndex { y += extent }
            if let f = frames[id] { out[id] = y - f.minY }
            y += step(id)
        }
        if let g = frames[grabbed] {
            for id in block {
                guard let f = frames[id] else { continue }
                out[id] = blockOffset(id) - blockOffset(grabbed) - (f.minY - g.minY)
            }
        }
        return out
    }
}
