import AppKit
import BrattyTokens
import SwiftUI

// The sidebar's context menus as real `NSMenu`s: a SwiftUI `.contextMenu` cannot host a view, and
// the color / icon grids are one.

/// A grid entry of the row menu: `cells` laid out `columns` wide.
public struct RowMenuGrid {
    public let columns: Int
    public let cells: [RowMenuItem]
}

enum RowMenu {
    /// Pop a menu up at the pointer (tests replace it: a popped menu blocks).
    @MainActor static var present: (NSMenu) -> Void = { $0.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }

    static func nsMenu(_ items: [RowMenuItem?]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            guard let item else { menu.addItem(.separator()); continue }
            let ns: NSMenuItem
            if let grid = item.grid {
                ns = NSMenuItem()
                ns.view = RowMenuGridView(grid)
            } else if let children = item.children {
                ns = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
                ns.submenu = nsMenu(children)
            } else {
                ns = ClosureMenuItem(title: item.title, run: item.run)
            }
            ns.state = item.checked ? .on : .off
            ns.isEnabled = item.enabled
            menu.addItem(ns)
        }
        return menu
    }
}

final class RowMenuGridView: NSView {
    private static let cell: CGFloat = 26, gap: CGFloat = 4, insetX: CGFloat = 12, insetY: CGFloat = 4
    private let size: NSSize

    init(_ grid: RowMenuGrid) {
        let rows = (grid.cells.count + grid.columns - 1) / grid.columns
        func span(_ n: Int) -> CGFloat { CGFloat(n) * Self.cell + CGFloat(n - 1) * Self.gap }
        size = NSSize(width: span(grid.columns) + 2 * Self.insetX, height: span(rows) + 2 * Self.insetY)
        super.init(frame: NSRect(origin: .zero, size: size))
        let step = Self.cell + Self.gap
        for (i, item) in grid.cells.enumerated() {
            let button = RowMenuCell(item)
            button.frame = NSRect(x: Self.insetX + CGFloat(i % grid.columns) * step,
                                  y: Self.insetY + CGFloat(i / grid.columns) * step, width: Self.cell, height: Self.cell)
            addSubview(button)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { size }
}

/// One swatch or symbol: a borderless button, so VoiceOver reads it by name and can press it.
final class RowMenuCell: NSButton {
    private let item: RowMenuItem
    var hovered = false { didSet { needsDisplay = true } }

    init(_ item: RowMenuItem) {
        self.item = item
        super.init(frame: .zero)
        title = ""
        isBordered = false
        toolTip = item.title
        setAccessibilityLabel(item.title)
        setAccessibilityValue(item.checked ? "selected" : nil)
        target = self
        action = #selector(choose)
        // .activeAlways: a menu's window is never key.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    @objc private func choose() {
        var menu = enclosingMenuItem?.menu
        while let parent = menu?.supermenu { menu = parent }
        menu?.cancelTracking()
        item.run()
    }

    override func draw(_ dirtyRect: NSRect) {
        func fill(_ color: NSColor) {
            color.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        if hovered { fill(BrattyTokens.Colors.rowSelected.nsColor) }
        if let swatch = item.swatch {
            let dot = bounds.insetBy(dx: 4, dy: 4)  // 18 pt
            swatch.setFill()
            NSBezierPath(ovalIn: dot).fill()
            guard item.checked else { return }
            BrattyTokens.Colors.inkOnTint.nsColor.setStroke()
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 1.5
            ring.stroke()
            // The ring alone is lost on a light menu: outline it in the swatch's own color.
            swatch.setStroke()
            let outline = NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1))
            outline.lineWidth = 1.5
            outline.stroke()
            draw("checkmark", size: 9, weight: .bold, color: BrattyTokens.Colors.onAccent.nsColor)
        } else if let symbol = item.symbol {
            if item.checked { fill(BrattyTokens.Colors.accent.nsColor) }
            draw(symbol, size: 15, weight: .regular, color: item.checked ? BrattyTokens.Colors.onAccent.nsColor : BrattyTokens.Colors.textPrimary.nsColor)
        }
    }

    private func draw(_ symbol: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: weight).applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
        // Wide symbols (server.rack) are scaled down to the cell, never stretched.
        let scale = min(1, (bounds.width - 2) / image.size.width, (bounds.height - 2) / image.size.height)
        let s = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: NSRect(x: bounds.midX - s.width / 2, y: bounds.midY - s.height / 2, width: s.width, height: s.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// Over a sidebar row or group header: answers right-click and Control-click with the menu and is
/// invisible to every other event, so the SwiftUI gestures underneath see them as before.
final class RowMenuClickView: NSView {
    var items: () -> [RowMenuItem?] = { [] }

    static func takes(_ event: NSEvent?) -> Bool {
        switch event?.type {
        case .rightMouseDown: true
        case .leftMouseDown: event?.modifierFlags.contains(.control) == true
        default: false
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        Self.takes(NSApp.currentEvent) ? super.hitTest(point) : nil
    }

    override func menu(for event: NSEvent) -> NSMenu? { RowMenu.nsMenu(items()) }
}

struct RowContextMenu: NSViewRepresentable {
    let items: () -> [RowMenuItem?]

    func makeNSView(context: Context) -> RowMenuClickView { RowMenuClickView() }
    func updateNSView(_ view: RowMenuClickView, context: Context) { view.items = items }
}

extension View {
    /// The row / group header context menu, built when it opens.
    func rowContextMenu(_ items: @escaping () -> [RowMenuItem?]) -> some View {
        overlay(RowContextMenu(items: items).accessibilityHidden(true))
            // The overlay is mouse-only: VoiceOver opens the same menu from the row's actions.
            .accessibilityAction(named: "Show Menu") {
                RowMenu.nsMenu(items()).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            }
    }
}
