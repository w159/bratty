import AppKit
import BrattyTokens

// Markdown to `NSAttributedString` through Foundation's parser. This code opens no connection: an
// image whose target has a URL scheme (http, https, data, file, "://") stays its alt text, so a remote
// file cannot make Bratty contact anyone, and only http, https and mailto links are clickable. An image
// whose target is a path on the same remote host is a candidate: it carries `imagePath` until the
// caller has fetched it (through the editor's own file system) and passes it back in `images`.

enum MarkdownPreview {
    /// On an image's alt text: the absolute remote path to fetch.
    static let imagePath = NSAttributedString.Key("brattyImagePath")
    static let maxImages = 12

    /// The absolute remote path for an image target, or nil when the target is not a plain path on the
    /// same host (a URL scheme, a control character, nothing left after normalizing).
    static func resolveImage(_ target: String, in directory: String) -> String? {
        let decoded = target.removingPercentEncoding ?? target
        for t in [target, decoded] {
            if t.isEmpty || t.hasPrefix("//") || t.contains("://") || t.lowercased().hasPrefix("data:") { return nil }
            // A scheme is a word before the first colon, ahead of any slash.
            if let colon = t.firstIndex(of: ":"), !t[..<colon].contains("/") { return nil }
            if t.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) { return nil }
        }
        var parts: [Substring] = decoded.hasPrefix("/") ? [] : directory.split(separator: "/", omittingEmptySubsequences: true)
        for part in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { _ = parts.popLast(); continue }  // at the root it stays the root
            guard FilesPage.isValidName(String(part)) else { return nil }
            parts.append(part)
        }
        return parts.isEmpty ? nil : "/" + parts.joined(separator: "/")
    }

    /// `images`: fetched pictures by absolute path; `width`: the text width an image is scaled down to.
    static func render(_ markdown: String, size: CGFloat, color: NSColor, directory: String = "/",
                       images: [String: NSImage] = [:], width: CGFloat = 600) -> NSAttributedString {
        // A reading face for prose; headings in the same family.
        func serif(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            return base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        }
        let body = serif(size + 1, .regular)
        let hairline = BrattyTokens.Colors.separator.nsColor
        func plain(_ s: String) -> NSAttributedString {
            NSAttributedString(string: s, attributes: [.font: body, .foregroundColor: color])
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else { return plain(markdown) }

        let mono = NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular)
        let shade = BrattyTokens.Colors.codeBlockBackground.nsColor
        let out = NSMutableAttributedString()

        // One block per innermost block identity; a table is one block.
        struct Block { var intent: PresentationIntent?; var key: Int; var runs: [AttributedString.Runs.Run] }
        var blocks: [Block] = []
        for run in parsed.runs {
            let parts = run.presentationIntent?.components ?? []
            let table = parts.first { if case .table = $0.kind { return true } else { return false } }
            let key = (table ?? parts.first)?.identity ?? 0
            if blocks.last?.key == key { blocks[blocks.count - 1].runs.append(run) } else {
                blocks.append(Block(intent: run.presentationIntent, key: key, runs: [run]))
            }
        }

        var imageCount = 0
        func inline(_ run: AttributedString.Runs.Run, font: NSFont) -> NSAttributedString {
            var text = String(parsed[run.range].characters)
            var path: String?
            if let url = run.imageURL {
                text = "[\(text.isEmpty ? "image" : text)]"
                if imageCount < maxImages, let p = resolveImage(url.relativeString, in: directory) {
                    imageCount += 1
                    if let image = images[p] {
                        let scale = min(1, width / max(image.size.width, 1))
                        let attachment = NSTextAttachment()
                        attachment.image = image
                        attachment.bounds = CGRect(x: 0, y: 0, width: image.size.width * scale, height: image.size.height * scale)
                        return NSAttributedString(attachment: attachment)
                    }
                    path = p
                }
            }
            let intent = run.inlinePresentationIntent ?? []
            var f = font
            if intent.contains(.code) { f = .monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular) }
            if intent.contains(.stronglyEmphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
            if intent.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
            var a: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: color]
            if intent.contains(.code) { a[.backgroundColor] = shade }
            if intent.contains(.strikethrough) { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if run.imageURL == nil, let url = run.link, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                a[.link] = url
            }
            if let path { a[imagePath] = path }
            return NSAttributedString(string: text, attributes: a)
        }

        var seenItems: Set<Int> = []
        // The block after a table or a code box needs air above it.
        var afterBox = false
        for block in blocks {
            var level = 0, depth = 0, quote = 0, item: (id: Int, number: Int)?, ordered: Bool?
            var code = false, rule = false, columns = 0, table = false
            for c in block.intent?.components ?? [] {  // innermost first
                switch c.kind {
                case .header(let l): level = l
                case .codeBlock: code = true
                case .thematicBreak: rule = true
                case .blockQuote: quote += 1
                case .listItem(let n): if item == nil { item = (c.identity, n) }
                case .orderedList: depth += 1; if ordered == nil { ordered = true }
                case .unorderedList: depth += 1; if ordered == nil { ordered = false }
                case .table(let cols): table = true; columns = cols.count
                default: break
                }
            }
            let para = NSMutableParagraphStyle()
            para.paragraphSpacing = size * 0.75
            para.lineSpacing = size * 0.2
            var indent = CGFloat(quote) * 18
            let text = NSMutableAttributedString()
            var extra: [NSAttributedString.Key: Any] = [:]

            if rule {
                // A rule is an empty block with a top border.
                let line = NSTextBlock()
                line.setWidth(1, type: .absoluteValueType, for: .border, edge: .minY)
                line.setBorderColor(hairline)
                line.setValue(100, type: .percentageValueType, for: .width)
                para.textBlocks = [line]
                text.append(plain(" "))
            } else if table {
                // Cells by (row, column).
                var rows: [[String]] = [], rowID = -1
                for run in block.runs {
                    var column = 0, row = 0
                    for c in run.presentationIntent?.components ?? [] {
                        if case .tableCell(let i) = c.kind { column = i }
                        if case .tableRow = c.kind { row = c.identity }
                        if case .tableHeaderRow = c.kind { row = c.identity }
                    }
                    if row != rowID { rows.append(Array(repeating: "", count: max(columns, 1))); rowID = row }
                    if column < rows[rows.count - 1].count { rows[rows.count - 1][column] += String(parsed[run.range].characters) }
                }
                // A real table: hairlines between the rows, cells wrap.
                let grid = NSTextTable()
                grid.numberOfColumns = max(columns, 1)
                grid.collapsesBorders = true
                grid.hidesEmptyCells = false
                for (r, cells) in rows.enumerated() {
                    for (column, cell) in cells.enumerated() {
                        let box = NSTextTableBlock(table: grid, startingRow: r, rowSpan: 1, startingColumn: column, columnSpan: 1)
                        box.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                        box.setBorderColor(hairline)
                        box.setWidth(8, type: .absoluteValueType, for: .padding)
                        box.setWidth(2, type: .absoluteValueType, for: .padding, edge: .minX)
                        let style = NSMutableParagraphStyle()
                        style.textBlocks = [box]
                        // The last row carries the block spacing.
                        if r == rows.count - 1 { style.paragraphSpacing = size }
                        text.append(NSAttributedString(string: cell + "\n", attributes: [
                            .font: r == 0 ? serif(size, .semibold) : serif(size, .regular), .foregroundColor: color,
                            .paragraphStyle: style]))
                    }
                }
            } else if code {
                var s = block.runs.map { String(parsed[$0.range].characters) }.joined()
                if s.hasSuffix("\n") { s.removeLast() }
                // U+2028 keeps the block one paragraph, so its background and spacing are even.
                text.append(NSAttributedString(string: s.replacingOccurrences(of: "\n", with: "\u{2028}"),
                                               attributes: [.font: mono, .foregroundColor: color]))
                let box = NSTextBlock()
                box.backgroundColor = shade
                box.setWidth(12, type: .absoluteValueType, for: .padding)
                box.setWidth(1, type: .absoluteValueType, for: .border)
                box.setBorderColor(hairline)
                box.setValue(100, type: .percentageValueType, for: .width)
                para.textBlocks = [box]
            } else {
                let scale: [CGFloat] = [2.0, 1.6, 1.35, 1.2, 1.1, 1.0]
                let font = level > 0 ? serif((size * scale[min(level, 6) - 1]).rounded(), .bold) : body
                for run in block.runs { text.append(inline(run, font: font)) }
                if let item {
                    let marker = seenItems.insert(item.id).inserted ? (ordered == true ? "\(item.number)." : "\u{2022}") : ""
                    text.insert(plain(marker + "\t"), at: 0)
                    indent += CGFloat(depth - 1) * 22
                    para.tabStops = [NSTextTab(textAlignment: .left, location: indent + 22)]
                    para.firstLineHeadIndent = indent
                    para.headIndent = indent + 22
                    para.paragraphSpacing = size * 0.2
                }
            }
            if item == nil {
                if quote > 0 {
                    // The bar is the block's left border.
                    let bar = NSTextBlock()
                    bar.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
                    bar.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
                    bar.setBorderColor(BrattyTokens.Colors.accent.nsColor)
                    bar.setValue(100, type: .percentageValueType, for: .width)
                    para.textBlocks = [bar] + para.textBlocks
                } else {
                    para.firstLineHeadIndent = indent
                    para.headIndent = indent
                }
            }
            if level > 0, out.length > 0 { para.paragraphSpacingBefore = size * 1.2 }
            if afterBox { para.paragraphSpacingBefore = max(para.paragraphSpacingBefore, size * 0.9) }
            afterBox = table || code
            // A table's cells are already whole paragraphs with their own blocks.
            if !table {
                extra[.paragraphStyle] = para
                text.append(plain("\n"))
                text.addAttributes(extra, range: NSRange(location: 0, length: text.length))
            }
            out.append(text)
        }
        return out
    }
}
