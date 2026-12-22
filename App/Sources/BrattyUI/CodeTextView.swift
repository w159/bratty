import AppKit
import BrattyTokens

private typealias T = BrattyTokens

/// The editor's text view: the line with the cursor is marked.
final class CodeTextView: NSTextView {
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard selectedRange().length == 0, let layout = layoutManager, textContainer != nil else { return }
        let s = string as NSString
        let at = min(selectedRange().location, s.length)
        var line: NSRect
        if at == s.length, s.length == 0 || s.character(at: s.length - 1) == 10 {
            line = layout.extraLineFragmentRect
        } else {
            let glyphs = layout.glyphRange(forCharacterRange: s.lineRange(for: NSRange(location: at, length: 0)),
                                           actualCharacterRange: nil)
            line = .null
            layout.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in line = line.union(rect) }
        }
        guard !line.isNull else { return }
        T.Colors.currentLine.nsColor.setFill()
        NSRect(x: 0, y: line.minY + textContainerOrigin.y, width: bounds.width, height: line.height).fill(using: .sourceOver)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        needsDisplay = true
    }
}

/// Comments, strings, numbers and common keywords, as temporary attributes (the text and undo are untouched).
/// ponytail: one regex over the whole file, no grammar; a real highlighter if the colors are ever wrong enough.
enum SyntaxColors {
    static let maxLength = 200_000
    private static let hashComments: Set<String> = ["sh", "bash", "zsh", "fish", "py", "rb", "yaml", "yml", "toml", "conf", "env", "ini",
                                                    "pl", "tf", "mk", "makefile", "dockerfile"]
    private static let slashComments: Set<String> = ["swift", "js", "jsx", "ts", "tsx", "go", "rs", "c", "h", "cpp", "hpp", "m", "java",
                                                     "kt", "cs", "css", "scss", "zig", "php", "scala"]
    private static let keywords = "as|async|await|break|case|catch|class|const|continue|def|default|defer|do|done|echo|elif|else|enum|esac|"
        + "except|export|extends|extension|false|fi|final|for|from|func|function|guard|if|impl|import|in|interface|let|local|match|mod|"
        + "mut|new|nil|none|None|null|package|private|protocol|pub|public|raise|return|self|set|static|struct|super|switch|then|this|"
        + "throw|throws|true|True|False|try|type|use|var|void|while|with|yield"

    static func apply(to view: NSTextView, path: String) {
        guard let layout = view.layoutManager else { return }
        let text = view.string
        let all = NSRange(location: 0, length: (text as NSString).length)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        let file = (path as NSString).lastPathComponent.lowercased()
        let kind = (file as NSString).pathExtension.isEmpty ? file : (file as NSString).pathExtension
        let comment: String? = hashComments.contains(kind) ? #"(?<![\w$&{])#[^\n]*"#
            : slashComments.contains(kind) ? #"(?<![:\\])//[^\n]*|/\*[\s\S]*?\*/"# : nil
        guard all.length <= maxLength, comment != nil || kind == "json" else { return }
        let pattern = "(\(comment ?? "(?!)"))"
            + #"|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')"#
            + #"|(\b\d+(?:\.\d+)?\b)"#
            + "|(\\b(?:\(keywords))\\b)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
        let colors = [T.Colors.syntaxComment, T.Colors.syntaxString, T.Colors.syntaxNumber, T.Colors.syntaxKeyword].map(\.nsColor)
        regex.enumerateMatches(in: text, range: all) { match, _, _ in
            guard let match, let group = (1...4).first(where: { match.range(at: $0).location != NSNotFound }) else { return }
            layout.addTemporaryAttribute(.foregroundColor, value: colors[group - 1], forCharacterRange: match.range)
        }
    }
}
