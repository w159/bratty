import AppKit
import BrattyTokens

private typealias T = BrattyTokens

/// A button drawn from the theme's tokens: the system bezel ignores them.
final class ThemedButton: NSButton {
    enum Look { case icon, bordered, prominent, toggle, row }
    private(set) var look = Look.bordered
    private var hovering = false { didSet { needsDisplay = true } }

    convenience init(title: String, look: Look = .bordered) {
        self.init(frame: .zero)
        self.title = title
        configure(look)
    }

    convenience init(symbol: String, label: String) {
        self.init(frame: .zero)
        title = ""
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        toolTip = label
        setAccessibilityLabel(label)
        configure(.icon)
    }

    private func configure(_ look: Look) {
        self.look = look
        isBordered = false
        if look == .toggle { setButtonType(.pushOnPushOff) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    override var state: NSControl.StateValue { didSet { needsDisplay = true } }

    private var text: NSAttributedString {
        let color: T.DynamicColor = look == .prominent && isEnabled ? T.Colors.onAccent
            : isEnabled ? (look == .toggle && state != .on ? T.Colors.textTertiary : T.Colors.textPrimary)
            : T.Colors.textTertiary
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingMiddle
        p.alignment = look == .row ? .left : .center
        return NSAttributedString(string: title, attributes: [.font: T.Typography.body.nsFont, .foregroundColor: color.nsColor,
                                                              .paragraphStyle: p])
    }

    override var intrinsicContentSize: NSSize {
        look == .icon ? NSSize(width: 26, height: 26) : NSSize(width: ceil(text.size().width) + 22, height: 24)
    }
    override func sizeToFit() { setFrameSize(intrinsicContentSize) }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: T.Radius.control, yRadius: T.Radius.control)
        let lit = isEnabled && (hovering || isHighlighted)
        if look == .prominent && isEnabled {
            T.Colors.accent.nsColor.setFill()
            box.fill()
        } else if lit || (look == .toggle && state == .on) {
            T.Colors.controlHover.nsColor.setFill()
            box.fill()
        }
        if look == .bordered || (look == .prominent && !isEnabled) || look == .toggle {
            T.Colors.border.nsColor.setStroke()
            box.stroke()
        }
        if let image {
            let tint = (isEnabled ? T.Colors.textSecondary : T.Colors.textTertiary).nsColor
            let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium).applying(.init(paletteColors: [tint]))
            let symbol = image.withSymbolConfiguration(config) ?? image
            let s = symbol.size
            symbol.draw(in: NSRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height),
                        from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.45, respectFlipped: true, hints: nil)
        } else {
            let t = text, h = ceil(t.size().height)
            t.draw(with: NSRect(x: 11, y: (bounds.height - h) / 2, width: max(0, bounds.width - 22), height: h),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
}
