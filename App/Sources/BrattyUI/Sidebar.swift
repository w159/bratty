import AppKit
import QuartzCore
import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

// SwiftUI is used only here (sidebar + titlebar buttons), never in the terminal path.

/// Hosting view that takes the first click even when the window is not key,
/// and never keeps keyboard focus (the controller hands it back to a pane).
final class SidebarHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
}

/// The named coordinate space rows report their frames in (drag-and-drop, `SidebarReorder.swift`):
/// the rows' scroll content, not the window, so a frame tracks a row through scrolling.
private let sidebarRowsSpace = "sidebarRows"

/// Collects every visible row's frame (`sidebarRowsSpace`), keyed by workspace id, as laid out
/// (drag offsets not included), for the drag gesture and the rows' drag offsets (`SidebarDragGeometry`).
private struct SidebarRowFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// The rows' frames, read by the drag gesture and the drag offsets only: kept out of SwiftUI's
/// state so a frame change (a row growing a second line) doesn't re-evaluate every row.
final class SidebarRowFrameStore {
    var frames: [String: CGRect] = [:]
}

struct SidebarView: View {
    let model: AppModel
    let controller: BrattyController
    /// The hosting view's root, made once: a plain reference is as stable as `@State` here (and tests can read it).
    let rowFrames = SidebarRowFrameStore()

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                GeometryReader { viewport in
                    ScrollView(.vertical) {
                        let drag = model.sidebarDrag
                        let shifts = drag.map { dragOffsets($0) } ?? [:]
                        VStack(spacing: T.Layout.rowGap) {
                            ForEach(model.sidebarItems) { item in
                                SidebarRowMotion(model: model, id: item.id, shift: shifts[item.id] ?? 0,
                                                 lifted: drag?.ids.contains(item.id) ?? false) {
                                    switch item {
                                    case .header(let name, let count, let collapsed):
                                        SidebarGroupHeader(name: name, count: count, collapsed: collapsed, controller: controller)
                                    case .row(let ws):
                                        WorkspaceRow(ws: ws, selected: ws.id == model.selectedID,
                                                     inSelection: model.isInSelection(ws),
                                                     hover: drag == nil && model.hoveredRowID == ws.id,
                                                     controller: controller, rowFrames: rowFrames)
                                    }
                                }
                            }
                        }
                        .padding(.top, T.Spacing.s)
                        .padding(.bottom, T.Spacing.m)
                        .animation(T.Motion.reduceMotion ? nil : .easeOut(duration: T.Motion.selection), value: model.selectedID)
                        .animation(T.Motion.reduceMotion ? nil : .easeOut(duration: T.Motion.selection), value: model.selection)
                        // Right-click below the rows: the launcher. Behind them, so a row keeps its own menu.
                        .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
                        .background(RowContextMenu(items: { controller.launcherMenu() }).accessibilityHidden(true))
                    }
                    .scrollIndicators(.never)
                    .coordinateSpace(name: sidebarRowsSpace)
                    .onPreferenceChange(SidebarRowFrames.self) { rowFrames.frames = $0 }
                    .background(SidebarDragAutoScroll(model: model, controller: controller, proxy: proxy,
                                                      viewportHeight: viewport.size.height))
                }
            }
            Button { controller.openDashboard() } label: {
                Label("Dashboard", systemImage: "square.grid.2x2")
                    .font(T.Typography.rowSubtitle.font).foregroundStyle(T.Colors.textSecondary.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, T.Spacing.xl).padding(.vertical, T.Spacing.s)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dashboard (Shift-Command-O)")
            HistorySection(history: controller.history)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.brattyMotion, model.pulseMotion)
        // Ahead of the first menu: which agents are installed.
        .task { AgentTools.refresh() }
        // The surface (translucent material + Nord tint, or the opaque fallback) is drawn by
        // `SidebarBackdrop` behind this view, full height, titlebar included.
    }

    /// Every row's shift for the drag's current slot: evaluated when the slot changes, not per move.
    private func dragOffsets(_ drag: AppModel.SidebarDrag) -> [String: CGFloat] {
        SidebarDragGeometry(order: model.sidebarItems.map(\.id), moving: Set(drag.ids), frames: rowFrames.frames)
            .offsets(grabbed: drag.grabbedID, dropIndex: drag.dropIndex)
    }
}

/// A row's place in a drag: the rows being dragged lift (an elevated card, slightly larger) and
/// follow the pointer live; the others slide by `shift` to open the drop slot, and everything
/// springs into place on drop or Esc. Only a lifted row reads the per-move pointer, so a mouse
/// move re-renders just these wrappers, never the rows inside them.
struct SidebarRowMotion<Content: View>: View {
    let model: AppModel
    let id: String
    let shift: CGFloat
    let lifted: Bool
    @ViewBuilder let content: Content

    private struct Pose: Equatable { let shift: CGFloat; let lifted: Bool }

    var body: some View {
        let follow = lifted ? (model.sidebarDragPointer?.translation ?? 0) : 0
        content
            .background {
                if lifted {
                    RoundedRectangle(cornerRadius: WorkspaceRowContent.radius, style: .continuous)
                        .fill(T.Colors.elevatedBackground.color)
                        .overlay(RoundedRectangle(cornerRadius: WorkspaceRowContent.radius, style: .continuous)
                            .strokeBorder(T.Colors.border.color, lineWidth: 0.5))
                        .shadow(color: T.Colors.shadow.color.opacity(0.18), radius: 8, y: 3)
                        .padding(.horizontal, T.Layout.rowInsetX)
                        .transition(.opacity)
                }
            }
            .scaleEffect(lifted ? 1.02 : 1)
            .offset(y: shift + follow)
            // Slot changes, lift, drop and Esc animate; the pointer itself is followed as is.
            .animation(T.Motion.reduceMotion ? nil : T.Motion.reorder, value: Pose(shift: shift, lifted: lifted))
            .zIndex(lifted ? 1 : 0)
            // After the offset: the frame as laid out, so the drag geometry never sees its own shifts.
            .background(GeometryReader { geo in
                Color.clear.preference(key: SidebarRowFrames.self, value: [id: geo.frame(in: .named(sidebarRowsSpace))])
            })
    }
}

/// Auto-scroll near the list's ends while dragging: its own view so that following the pointer
/// re-evaluates only this, not the sidebar.
private struct SidebarDragAutoScroll: View {
    let model: AppModel
    let controller: BrattyController
    let proxy: ScrollViewProxy
    let viewportHeight: CGFloat

    var body: some View {
        Color.clear.onChange(of: model.sidebarDragPointer) { _, _ in
            controller.sidebarAutoScroll(proxy: proxy, viewportHeight: viewportHeight)
        }
    }
}

/// The workspace's color: the only place it shows (row, content header, input legend; R7).
struct AccentChip: View {
    let accent: Int
    var size: CGFloat = T.Layout.accentChipSize
    /// The workspace's resolved color (`Workspace.color`); nil: the palette accent.
    var color: NSColor?
    var body: some View {
        RoundedRectangle(cornerRadius: size >= 8 ? T.Radius.accentChip : 2, style: .continuous)
            .fill(color.map { Color(nsColor: $0) } ?? T.Colors.workspaceAccents[accent % T.Colors.workspaceAccents.count].color)
            .frame(width: size, height: size)
    }
}

/// A sidebar row (POLISH.md 4): chip · title · one state indicator; line 2 only when there is
/// something to say. Selection is a neutral pill behind unchanged text. On hover the trailing
/// slot is a × that closes the row (or the multi-selection it is part of).
struct WorkspaceRow: View {
    let ws: Workspace
    /// The active workspace (on screen).
    let selected: Bool
    /// Drawn with a selection pill (the active row, or any row of a multi-selection).
    let inSelection: Bool
    let hover: Bool
    let controller: BrattyController
    /// Every visible row's frame (`sidebarRowsSpace`), for the drag gesture to compute a drop slot.
    let rowFrames: SidebarRowFrameStore

    var body: some View {
        let detail = ws.sidebarDetail(now: controller.model.clock)
        let title = ws.rowTitle
        let targets = hover ? controller.closeTargets(for: ws).count : 1
        VStack(alignment: .leading, spacing: 0) {
        WorkspaceRowContent(title: title, accent: ws.accent, state: ws.rowIndicator,
                            detail: detail, unread: ws.unread,
                            selected: selected, inSelection: inSelection, hover: hover,
                            unattended: ws.unattendedSince != nil, pulse: controller.model.pulseMotion,
                            reduceMotion: controller.model.reduceMotion, waiting: ws.waitsForUsageLimit,
                            color: ws.color, pinned: ws.pinned, tinted: ws.colorChosen,
                            icon: ws.symbol, pathTitle: (ws.customTitle ?? "").isEmpty)
            .contentShape(Rectangle())
            .onTapGesture { controller.clickRow(ws, modifiers: BrattyWindow.clickModifiers) }
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                if BrattyWindow.clickModifiers.isDisjoint(with: [.command, .shift]) { controller.promptRename(ws) }
            })
            // A small threshold so a plain click (select), ⌘/⇧-click and the double-click above
            // all still land as taps: this only starts once the pointer has moved past it.
            // The named space is the scroll content, not this row: the row moving under the
            // pointer (it follows it) doesn't feed back into the location.
            .simultaneousGesture(DragGesture(minimumDistance: 8, coordinateSpace: .named(sidebarRowsSpace))
                .onChanged { value in
                    // The rows this drag carries (fixed when it started; a selection change mid-drag
                    // must not shift where the others are counted from).
                    let ids = Set(controller.model.sidebarDrag?.ids ?? controller.closeTargets(for: ws).map(\.id))
                    let moved = value.location.y - value.startLocation.y
                    let idx = SidebarDragGeometry(order: controller.model.sidebarItems.map(\.id), moving: ids, frames: rowFrames.frames)
                        .dropIndex(grabbed: ws.id, translation: moved)
                    controller.sidebarDragUpdate(ws, dropIndex: idx, pointerY: value.location.y, translation: moved)
                }
                .onEnded { _ in controller.sidebarDragEnded() })
            .help(ws.rowHelp)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(inSelection ? [.isSelected, .isButton] : [.isButton])
            .accessibilityValue([inSelection && controller.model.isMultiSelection
                                    ? "\(controller.model.selection.count) workspaces selected" : nil,
                                 ws.unattendedSince == nil ? nil : controller.waitingLabel(ws)]
                                    .compactMap { $0 }.joined(separator: ", "))
            .accessibilityAction(named: "Close \(title)") { controller.closeFromRow(ws) }
            .accessibilityAction(named: "Move Up") { controller.moveWorkspace(from: ws, by: -1) }
            .accessibilityAction(named: "Move Down") { controller.moveWorkspace(from: ws, by: 1) }
            // Outside the row's tap gesture: a click on the × never selects the row first.
            .overlay(alignment: .topTrailing) {
                if hover {
                    RowCloseButton(label: Self.closeLabel(title), help: Self.closeHelp(controller.closeTitle(count: targets)),
                                   ink: ws.colorChosen && selected ? T.Colors.inkOnTint.nsColor : nil) {
                        controller.closeFromRow(ws)
                    }
                    .padding(.top, Self.closeTop(detail != nil))
                    .padding(.trailing, Self.closeTrailing)
                }
            }
            .onHover { inside in
                if inside { controller.model.hoveredRowID = ws.id }
                else if controller.model.hoveredRowID == ws.id { controller.model.hoveredRowID = nil }
            }
            .rowContextMenu { controller.rowMenu(for: ws) }
        // Outside the row's gestures, so its button gets the click.
        TmuxRow(monitor: controller.tmux, workspaceID: ws.id) { controller.runInSplit($0, from: ws.focusedPane) }
            .padding(.leading, WorkspaceRowContent.tileSize + T.Spacing.m)
        }
    }

    static func closeLabel(_ title: String) -> String { "Close \(title)" }
    /// "Close Workspace (⇧⌘W)": the Close Workspace shortcut (Ghostty's `close_window`, ⇧⌘W by default).
    static func closeHelp(_ title: String) -> String { "\(title) (⇧⌘W)" }

    /// The × centered on line 1's trailing 12pt slot, its hit target `rowCloseButtonSize` square.
    static let closeTrailing = T.Layout.rowInsetX + T.Layout.rowPaddingX + 7 - T.Layout.rowCloseButtonSize / 2
    static func closeTop(_ twoLines: Bool) -> CGFloat {
        let h = twoLines ? T.Layout.workspaceRowHeightDouble : T.Layout.workspaceRowHeightSingle
        let content = T.Typography.rowTitle.lineHeight + (twoLines ? T.Layout.rowLineGap + T.Typography.rowSubtitle.lineHeight : 0)
        return (h - content) / 2 + T.Typography.rowTitle.lineHeight / 2 - T.Layout.rowCloseButtonSize / 2
    }
}

/// The row above a group's run: chevron, name, and how many it hides when collapsed.
private struct SidebarGroupHeader: View {
    let name: String
    let count: Int
    let collapsed: Bool
    let controller: BrattyController

    var body: some View {
        SidebarGroupLabel(name: name, count: count, collapsed: collapsed)
        .contentShape(Rectangle())
        .onTapGesture { controller.toggleGroup(name) }
        .rowContextMenu { controller.groupMenu(for: name) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
    }
}

/// The header's look (also rendered by `bratty-apptest --row-shots`).
struct SidebarGroupLabel: View {
    let name: String
    let count: Int
    let collapsed: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .frame(width: 10)
            Text(name).textCase(.uppercase).tracking(0.6).lineLimit(1).truncationMode(.tail)
            if collapsed {
                Text("\(count)")
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .background(Capsule().fill(T.Colors.textPrimary.color.opacity(0.14)))
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(T.Colors.textSecondary.color)
        .padding(.horizontal, T.Layout.rowPaddingX)
        .padding(.vertical, 4)
        .padding(.horizontal, T.Layout.rowInsetX)
    }
}

/// The row ×: a small `xmark` in `textTertiary`; on hover `textSecondary` over a soft round fill.
struct RowCloseButton: View {
    let label: String
    let help: String
    var ink: NSColor? = nil
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(ink.map { Color(nsColor: $0) } ?? (hover ? T.Colors.textSecondary : T.Colors.textTertiary).color)
                .frame(width: T.Layout.rowCloseButtonSize, height: T.Layout.rowCloseButtonSize)
                .background(Circle().fill(hover ? ink.map { Color(nsColor: $0).opacity(0.2) } ?? T.Colors.controlHover.color : .clear).padding(2))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(label)
    }
}

/// The fills made from a row's color: all carry white text at 3:1 or better.
enum RowTint {
    /// The active row's gradient: lighter at the top, darker at the bottom.
    static let lighten: CGFloat = 1.08, darken: CGFloat = 0.92

    static func gradient(_ color: NSColor) -> (top: NSColor, bottom: NSColor) {
        let base = solid(color)
        return (scaled(base, lighten), scaled(base, darken))
    }

    /// `color`, darkened just enough that white reads on the gradient's lightest stop.
    static func solid(_ color: NSColor) -> NSColor {
        let c = color.usingColorSpace(.sRGB) ?? color
        var k: CGFloat = 1
        while 1.05 / (luminance(scaled(c, k * lighten)) + 0.05) < 3 { k -= 0.005 }
        return scaled(c, k)
    }

    // Scaling R, G and B alike scales HSB brightness and keeps hue and saturation.
    private static func scaled(_ c: NSColor, _ k: CGFloat) -> NSColor {
        NSColor(srgbRed: min(c.redComponent * k, 1), green: min(c.greenComponent * k, 1),
                blue: min(c.blueComponent * k, 1), alpha: 1)
    }

    /// WCAG relative luminance.
    static func luminance(_ color: NSColor) -> CGFloat {
        let c = color.usingColorSpace(.sRGB) ?? color
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
    }
}

/// How a row is drawn, as a value: active and inactive differ in fill, ring, bar, shadow and weight.
struct RowStyle: Equatable {
    enum Fill: Equatable {
        case clear
        /// A neutral pill: the primary text color at this opacity.
        case pill(Double)
        /// The row's color at this opacity over the sidebar.
        case tint(Double)
        /// The row's color, solid.
        case gradient
    }
    var fill: Fill
    var ring = false
    var bar = false
    var shadow = false
    var semibold = false
    var border = false

    static func make(colored: Bool, selected: Bool, inSelection: Bool = false, hover: Bool = false,
                     windowInactive: Bool = false, increaseContrast: Bool = false) -> RowStyle {
        if selected {
            return colored ? RowStyle(fill: .gradient, ring: true, shadow: true, semibold: true)
                // The ring keeps it apart from an inactive Gray row, which is also a gray fill with a bar.
                : RowStyle(fill: .pill(windowInactive ? 0.11 : 0.17), ring: true, bar: true, semibold: true)
        }
        var s: RowStyle
        if colored {
            s = RowStyle(fill: .tint(inSelection ? 0.42 : hover ? 0.34 : 0.22), bar: true)
        } else {
            s = RowStyle(fill: inSelection ? .pill(windowInactive ? 0.07 : 0.1) : hover ? .pill(0.05) : .clear)
        }
        s.border = increaseContrast
        return s
    }
}

/// What a row draws; also used as-is by the onboarding sheet's preview.
struct WorkspaceRowContent: View {
    let title: String
    let accent: Int
    let state: AgentDisplay
    let detail: Workspace.RowDetail?
    let unread: Int
    let selected: Bool
    var inSelection = false
    var hover = false
    /// Done / needs input and left unattended past the reminder delay.
    var unattended = false
    var pulse = true
    var reduceMotion = false
    /// Running, but waiting for a usage limit to reset (a still clock instead of the spinner).
    var waiting = false
    var color: NSColor?
    var pinned = false
    /// The user chose `color`: it fills the row, under the hover / selection pill.
    var tinted = false
    var icon = "terminal"
    /// The title is a path: it loses its head, not the last folder.
    var pathTitle = false
    static let tileSize: CGFloat = 22
    static let radius: CGFloat = 10
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let height = detail == nil ? T.Layout.workspaceRowHeightSingle : T.Layout.workspaceRowHeightDouble
        let style = RowStyle.make(colored: tinted && color != nil, selected: selected, inSelection: inSelection,
                                  hover: hover, windowInactive: activeState == .inactive,
                                  increaseContrast: contrast == .increased)
        HStack(spacing: T.Layout.accentChipGap) {
            tile(style)
            VStack(alignment: .leading, spacing: T.Layout.rowLineGap) {
                HStack(spacing: 0) {
                    Text(title)
                        .font(.system(size: 13, weight: style.semibold ? .semibold : .regular))
                        .foregroundStyle(inkColor ?? T.Colors.textPrimary.color)
                        .lineLimit(1)
                        .truncationMode(pathTitle ? .head : .tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(inkColor?.opacity(0.85) ?? T.Colors.textTertiary.color)
                            .padding(.leading, 6)
                            .accessibilityLabel("Pinned")
                    }
                    // Hovered, the trailing slot is the row's × (drawn by WorkspaceRow over it).
                    StateIndicator(display: state, unread: selected ? 0 : unread, unattended: unattended,
                                   pulse: pulse, reduceMotion: reduceMotion, waiting: waiting,
                                   ink: ink, fill: ink == nil ? nil : color.map(RowTint.solid))
                        .padding(.leading, 6)
                        .opacity(hover ? 0 : 1)
                }
                .frame(height: T.Typography.rowTitle.lineHeight)
                if let d = detail { line2(d) }
            }
        }
        .padding(.leading, T.Layout.rowPaddingX + 1)
        .padding(.trailing, T.Layout.rowPaddingX)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
        .background(background(style))
        .padding(.horizontal, T.Layout.rowInsetX)
    }

    private func line2(_ d: Workspace.RowDetail) -> some View {
        HStack(spacing: 4) {
            Image(systemName: d.glyph)
                .font(.system(size: 10, weight: .medium))
                .frame(width: 12)
                .accessibilityHidden(true)
            Text(d.text)
                .fontWeight(d.tone == .needsInput ? .medium : .regular)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let age = d.age {
                ageText(age, warn: d.contextWarn)
                    .monospacedDigit()
                    .opacity(hover ? 0 : 1)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(inkColor?.opacity(0.9) ?? color(d.tone))
        .frame(height: T.Typography.rowSubtitle.lineHeight)
    }

    /// `age` ends in the context size ("4m · 142k ctx"); with `warn` that last part takes the failed-state color.
    private func ageText(_ age: String, warn: Bool) -> Text {
        guard warn, age.hasSuffix(" ctx") else { return Text(verbatim: age) }
        let cut = age.dropLast(4).lastIndex(of: " ").map { age.index(after: $0) } ?? age.startIndex
        let size = Text(verbatim: String(age[cut...])).foregroundStyle(T.Colors.stateFailed.color)
        return Text("\(Text(verbatim: String(age[..<cut])))\(size)")
    }

    private func tile(_ style: RowStyle) -> some View {
        let onFill = style.fill == .gradient
        let own = tinted ? color.map(RowTint.solid) : nil
        return Image(systemName: icon)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(T.Colors.inkOnTint.color)
            .frame(width: Self.tileSize, height: Self.tileSize)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(onFill ? T.Colors.inkOnTint.color.opacity(0.22)
                      : Color(nsColor: own ?? RowTint.solid(T.Colors.accent.nsColor))))
            .accessibilityHidden(true)
    }

    private func background(_ style: RowStyle) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        let own = color.map { Color(nsColor: $0) } ?? .clear
        // Always one gradient view (a flat fill is two equal stops), so selection changes it in place.
        let stops: [Color]
        switch style.fill {
        case .clear: stops = [.clear, .clear]
        case .pill(let a): stops = Array(repeating: T.Colors.textPrimary.color.opacity(a), count: 2)
        case .tint(let a): stops = [own.opacity(a), own.opacity(a)]
        case .gradient:
            let g = RowTint.gradient(color ?? .clear)
            stops = [Color(nsColor: g.top), Color(nsColor: g.bottom)]
        }
        return ZStack(alignment: .leading) {
            LinearGradient(colors: stops, startPoint: .top, endPoint: .bottom)
            if style.bar { (tinted ? own : T.Colors.accent.color).frame(width: 3) }
        }
        .clipShape(shape)
        .overlay { if style.ring { shape.strokeBorder(style.fill == .gradient ? T.Colors.inkOnTint.color.opacity(0.85) : T.Colors.accent.color, lineWidth: 1.5) } }
        .overlay { if style.border { shape.strokeBorder(T.Colors.textSecondary.color, lineWidth: 1) } }
        .shadow(color: T.Colors.shadow.color.opacity(style.shadow ? 0.35 : 0), radius: 6, y: 2)
    }

    /// White on a solid fill; elsewhere the appearance's own text colors.
    private var ink: NSColor? { tinted && color != nil && selected ? T.Colors.inkOnTint.nsColor : nil }
    private var inkColor: Color? { ink.map { Color(nsColor: $0) } }

    private func color(_ tone: Workspace.RowDetail.Tone) -> Color {
        switch tone {
        case .needsInput: return T.Colors.stateNeedsInput.color
        case .secondary: return T.Colors.textSecondary.color
        case .tertiary: return T.Colors.textSecondary.color
        }
    }
}

/// The one state indicator in a row's trailing 12×12 slot.
struct StateIndicator: View {
    let display: AgentDisplay
    /// Unread alerts (0 on the selected row): a needs-input row shows the badge instead of the dot.
    let unread: Int
    /// Left unattended: the indicator breathes (accent check, a soft accent halo behind it), or a
    /// static accent ring under Reduce Motion.
    var unattended = false
    var pulse = true
    var reduceMotion = false
    var waiting = false
    /// On a tinted row: the text color, and the row's fill (the badge's number).
    var ink: NSColor?
    var fill: NSColor?

    var body: some View {
        if unattended && reduceMotion {
            plain.overlay(Circle().stroke(ink.map { Color(nsColor: $0) } ?? T.Colors.accent.color, lineWidth: 1.5).frame(width: 17, height: 17))
        } else if unattended {
            Pulse(animating: pulse) { plain }
        } else {
            plain
        }
    }

    private var plain: some View {
        HStack(spacing: 4) {
            if unread > 0 && (display == .idle || display.isNeedsInput) { Badge(count: unread, ink: ink, fill: fill) }
            StateGlyph(display: display, emphasized: unattended, waiting: waiting, ink: ink)
        }
    }
}

extension AgentDisplay {
    var isNeedsInput: Bool { if case .needsInput = self { return true }; return false }
}

struct StateGlyph: View {
    let display: AgentDisplay
    /// Unattended: the check takes the accent so it shows in peripheral vision.
    var emphasized = false
    /// Running but waiting for a usage limit: a still clock (nothing is working).
    var waiting = false
    /// Replaces every state color (tinted rows: white or near-black).
    var ink: NSColor?

    private func paint(_ token: BrattyTokens.DynamicColor) -> Color { ink.map { Color(nsColor: $0) } ?? token.color }

    /// The state's SF Symbol; nil: idle (nothing) or running (the spinner).
    static func symbol(_ display: AgentDisplay, waiting: Bool = false) -> String? {
        switch display {
        case .needsInput: return "questionmark.bubble.fill"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .running: return waiting ? "clock" : nil
        case .idle: return nil
        }
    }

    private var tint: BrattyTokens.DynamicColor {
        switch display {
        case .needsInput: return T.Colors.stateNeedsInput
        case .done: return emphasized ? T.Colors.accent : T.Colors.stateDone
        case .failed: return T.Colors.stateFailed
        case .running, .idle: return T.Colors.stateRunning
        }
    }

    var body: some View {
        Group {
            if let symbol = Self.symbol(display, waiting: waiting) {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(paint(tint))
            } else if case .running = display {
                Spinner(color: ink.flatMap(Workspace.hex).flatMap { UInt32($0.dropFirst(), radix: 16) }.map { BrattyTokens.DynamicColor($0) }
                        ?? T.Colors.stateRunning)
            }
        }
        .frame(width: 14, height: 14)
    }
}

/// May the sidebar animate (window seen, sidebar shown, motion not reduced)? Set by SidebarView
/// from `AppModel.pulseMotion`; the spinner and the unattended pulse stop when false.
struct BrattyMotionKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var brattyMotion: Bool {
        get { self[BrattyMotionKey.self] }
        set { self[BrattyMotionKey.self] = newValue }
    }
}

/// The running indicator: a neutral 3/4 arc turning once a second. A Core Animation rotation on
/// a shape layer (the render server runs it; SwiftUI never re-renders per frame). Without motion
/// (window hidden, Reduce Motion) it is the same arc, still.
struct Spinner: NSViewRepresentable {
    let color: BrattyTokens.DynamicColor
    @Environment(\.brattyMotion) private var motion

    final class Arc: NSView {
        let arc = CAShapeLayer()
        var color: BrattyTokens.DynamicColor? { didSet { applyColor() } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            arc.fillColor = nil
            arc.lineWidth = 1.5
            arc.lineCap = .round
            arc.strokeEnd = 0.75
            layer?.addSublayer(arc)
            setAccessibilityElement(false)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var intrinsicContentSize: NSSize { NSSize(width: 10, height: 10) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            arc.frame = bounds
            let d: CGFloat = 10, r = NSRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
            arc.path = CGPath(ellipseIn: r.insetBy(dx: 0.75, dy: 0.75), transform: nil)
            CATransaction.commit()
        }

        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); applyColor() }

        func applyColor() {
            guard let color else { return }
            effectiveAppearance.performAsCurrentDrawingAppearance { self.arc.strokeColor = color.nsColor.cgColor }
        }

        var isSpinning: Bool { arc.animation(forKey: "spin") != nil }

        func setSpinning(_ on: Bool) {
            guard on != isSpinning else { return }
            if on {
                let a = CABasicAnimation(keyPath: "transform.rotation.z")
                a.fromValue = 0
                a.toValue = -2 * Double.pi  // clockwise (layer y points up)
                a.duration = BrattyTokens.Motion.spinnerPeriod
                a.repeatCount = .infinity
                a.isRemovedOnCompletion = false
                arc.add(a, forKey: "spin")
            } else {
                arc.removeAnimation(forKey: "spin")
            }
        }
    }

    func makeNSView(context: Context) -> Arc { Arc(frame: NSRect(x: 0, y: 0, width: 10, height: 10)) }

    func updateNSView(_ v: Arc, context: Context) {
        v.color = color
        v.setSpinning(motion)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Arc, context: Context) -> CGSize? { CGSize(width: 10, height: 10) }
}

struct Badge: View {
    let count: Int
    var ink: NSColor?
    var fill: NSColor?
    var body: some View {
        Text("\(count)")
            .font(.system(size: T.Typography.badge.size, weight: .bold).monospacedDigit())
            .foregroundStyle(fill.map { Color(nsColor: $0) } ?? T.Colors.badgeText.color)
            .padding(.horizontal, 4.5)
            .frame(minWidth: T.Layout.badgeMinWidth, minHeight: T.Layout.badgeHeight, maxHeight: T.Layout.badgeHeight)
            .background(Capsule().fill(ink.map { Color(nsColor: $0) } ?? T.Colors.badgeBackground.color))
    }
}

// MARK: - Titlebar buttons (sidebar toggle, bell, +)

struct TitlebarCluster: View {
    let model: AppModel
    let controller: BrattyController

    var body: some View {
        HStack(spacing: 2) {
            IconButton(symbol: "sidebar.left", help: "Toggle Sidebar (⌃⌘S)") { controller.toggleSidebar() }
            ZStack(alignment: .topTrailing) {
                IconButton(symbol: "bell", help: "Notifications (⌥-click: Jump to Latest Unread, ⇧⌘U)") {
                    controller.bellClicked(modifiers: BrattyWindow.clickModifiers)
                }
                if model.totalUnread > 0 {
                    // At the glyph's top right; no ring (a sidebar-colored ring looks wrong on the material).
                    Text("\(model.totalUnread)")
                        .font(.system(size: 9, weight: .bold).monospacedDigit())
                        .foregroundStyle(T.Colors.badgeText.color)
                        .padding(.horizontal, 3.5)
                        .frame(minWidth: 14, minHeight: 14, maxHeight: 14)
                        .background(Capsule().fill(T.Colors.badgeBackground.color))
                        .offset(x: 3, y: -2)
                        .allowsHitTesting(false)
                }
            }
            IconButton(symbol: "plus", help: "New... (⌘N: New Workspace)") {
                RowMenu.present(RowMenu.nsMenu(controller.launcherMenu()))
            }
        }
        .frame(height: T.Layout.titlebarButtonSize)
    }

    static let width: CGFloat = 3 * T.Layout.titlebarButtonSize + 2 * 2
}

struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .regular))
                .frame(width: T.Layout.titlebarButtonSize, height: T.Layout.titlebarButtonSize)
                .foregroundStyle((hover ? T.Colors.titlebarIconHover : T.Colors.titlebarIcon).color)
                .background(RoundedRectangle(cornerRadius: T.Radius.control)
                    .fill(hover ? T.Colors.controlHover.color : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}
