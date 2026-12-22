import AppKit
import BrattyProjects
import BrattyTokens

private typealias T = BrattyTokens

// The tree of the Files page: an ordinary outline view (keyboard, multi-select, drag and drop,
// in-place rename) that draws its own rows: chevron, thin icon, guide lines, soft selection.

/// One outline row: an entry, or a loading / error / new-item row in place.
@MainActor
final class FileNode: NSObject {
    enum Kind: Equatable { case entry, loading, error(String), draft }
    let kind: Kind
    var entry: RemoteEntry
    /// The folder the row is in.
    let directory: String
    /// Folders: nil until first expanded.
    var children: [FileNode]?

    var path: String { FilesPage.join(directory, entry.name) }
    var isFolder: Bool { entry.isDirectory && (kind == .entry || kind == .draft) }
    var isItem: Bool { kind == .entry || kind == .draft }

    init(_ kind: Kind, directory: String, entry: RemoteEntry? = nil) {
        self.kind = kind
        self.directory = directory
        self.entry = entry ?? RemoteEntry(name: "", isDirectory: false, isSymlink: false, size: 0, modified: nil, permissions: "")
    }
}

/// Where a row's parts sit, so rows, guides and the header line up.
enum FileMetrics {
    static let rowHeight: CGFloat = 28
    static let indent: CGFloat = 18
    static let firstChevron: CGFloat = 20
    /// Center of the chevron (and of the guide line under it) at `level`.
    static func chevron(_ level: Int) -> CGFloat { firstChevron + CGFloat(level) * indent }
}

final class FileOutlineView: NSOutlineView {
    var onKey: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }
    // The cell draws its own chevron and indentation.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect { rect(ofRow: row) }
}

final class FileRowView: NSTableRowView {
    var level = 0
    private var hovered = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    private var pill: NSBezierPath {
        let x = level > 0 ? FileMetrics.chevron(level - 1) + 7 : 8
        return NSBezierPath(roundedRect: NSRect(x: x, y: 0.5, width: max(0, bounds.width - x - 10), height: bounds.height - 1),
                            xRadius: 6, yRadius: 6)
    }
    override func drawBackground(in dirtyRect: NSRect) {
        guard hovered, !isSelected else { return }
        T.Colors.rowHover.nsColor.setFill()
        pill.fill()
    }
    override func drawSelection(in dirtyRect: NSRect) {
        (isEmphasized ? T.Colors.rowSelected : T.Colors.rowSelectedInactive).nsColor.setFill()
        pill.fill()
    }
    override func drawDraggingDestinationFeedback(in dirtyRect: NSRect) {
        T.Colors.focusRing.nsColor.setStroke()
        pill.stroke()
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

/// Thin outline glyphs on a 16pt grid (flipped coordinates).
enum FileGlyph {
    case folder, folderOpen, file, chevronRight, chevronDown

    func draw(at origin: NSPoint, color: NSColor) {
        let path = NSBezierPath()
        path.lineWidth = 1.2
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        func line(_ points: [(CGFloat, CGFloat)], close: Bool = false) {
            for (i, p) in points.enumerated() {
                let point = NSPoint(x: origin.x + p.0, y: origin.y + p.1)
                if i == 0 { path.move(to: point) } else { path.line(to: point) }
            }
            if close { path.close() }
        }
        switch self {
        case .folder:
            line([(1.5, 3), (6, 3), (7.8, 4.8), (14.5, 4.8), (14.5, 13), (1.5, 13)], close: true)
        case .folderOpen:
            line([(1.5, 12.5), (1.5, 3), (6, 3), (7.8, 4.8), (12.8, 4.8), (12.8, 7)])
            line([(1.5, 13), (4, 7), (15.2, 7), (12.8, 13)], close: true)
        case .file:
            line([(3, 1.5), (9.5, 1.5), (13, 5), (13, 14.5), (3, 14.5)], close: true)
            line([(9.3, 1.8), (9.3, 5.2), (12.7, 5.2)])
            line([(5.5, 8.5), (10.5, 8.5)])
            line([(5.5, 11.3), (10.5, 11.3)])
        case .chevronRight:
            line([(6.3, 4.5), (9.8, 8), (6.3, 11.5)])
        case .chevronDown:
            line([(4.5, 6.3), (8, 9.8), (11.5, 6.3)])
        }
        color.setStroke()
        path.stroke()
    }
}

/// What a row shows besides its entry.
struct FileCellStyle {
    var level = 0
    var expanded = false
    var git: FileChange.Kind?
    /// Size and date, in a wide panel.
    var detail = ""
}

/// Draws the row; only the name is a subview, so it can be edited in place.
final class FileCell: NSTableCellView {
    var node: FileNode?
    var style = FileCellStyle()

    override var isFlipped: Bool { true }

    private var nameX: CGFloat { FileMetrics.chevron(style.level) + 31 }

    override func resizeSubviews(withOldSize oldSize: NSSize) { place() }
    override func layout() {
        super.layout()
        place()
    }
    func place() {
        guard let field = textField else { return }
        let h = ceil(field.intrinsicContentSize.height)
        var trailing: CGFloat = 16
        if style.git != nil { trailing += 18 }
        if !style.detail.isEmpty { trailing += ceil((style.detail as NSString).size(withAttributes: detailAttributes).width) + 12 }
        let isMessage = node.map { !$0.isItem } ?? false
        let x = isMessage ? FileMetrics.chevron(style.level) + 12 : nameX
        field.frame = NSRect(x: x - 2, y: (bounds.height - h) / 2, width: max(0, bounds.width - x - trailing), height: h)
    }

    private var detailAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedDigitSystemFont(ofSize: T.Typography.rowMeta.size, weight: .regular),
         .foregroundColor: T.Colors.textTertiary.nsColor]
    }

    override func draw(_ dirtyRect: NSRect) {
        T.Colors.separator.nsColor.setFill()
        for level in 0..<style.level {
            NSRect(x: FileMetrics.chevron(level) - 0.5, y: 0, width: 1, height: bounds.height).fill()
        }
        guard let node, node.isItem else { return }
        let center = FileMetrics.chevron(style.level), y = (bounds.height - 16) / 2
        let ink = T.Colors.textSecondary.nsColor
        if node.isFolder, node.kind == .entry {
            (style.expanded ? FileGlyph.chevronDown : .chevronRight).draw(at: NSPoint(x: center - 8, y: y), color: ink)
        }
        let glyph: FileGlyph = node.isFolder ? (style.expanded ? .folderOpen : .folder) : .file
        glyph.draw(at: NSPoint(x: center + 10, y: y), color: ink)
        if node.entry.isSymlink {
            T.Colors.accent.nsColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: center + 9, y: y + 10, width: 5, height: 5)).fill()
        }
        var right = bounds.width - 18
        if let git = style.git {
            let (letter, color): (String, BrattyTokens.DynamicColor) = switch git {
            case .added: ("A", T.Colors.stateDone)
            case .untracked: ("U", T.Colors.stateDone)
            case .modified: ("M", T.Colors.stateNeedsInput)
            case .renamed: ("R", T.Colors.stateNeedsInput)
            case .deleted: ("D", T.Colors.stateFailed)
            case .conflicted: ("!", T.Colors.stateFailed)
            }
            if node.isFolder {
                color.nsColor.withAlphaComponent(0.8).setFill()
                NSBezierPath(ovalIn: NSRect(x: right - 8, y: bounds.midY - 2.5, width: 5, height: 5)).fill()
            } else {
                let attributes: [NSAttributedString.Key: Any] = [.font: T.Typography.rowMeta.nsFont, .foregroundColor: color.nsColor]
                let size = (letter as NSString).size(withAttributes: attributes)
                (letter as NSString).draw(at: NSPoint(x: right - size.width, y: (bounds.height - size.height) / 2), withAttributes: attributes)
            }
            right -= 18
        }
        if !style.detail.isEmpty {
            let size = (style.detail as NSString).size(withAttributes: detailAttributes)
            (style.detail as NSString).draw(at: NSPoint(x: right - size.width, y: (bounds.height - size.height) / 2),
                                            withAttributes: detailAttributes)
        }
    }
}
