import Foundation

/// The message never quotes file content (it may be a secret).
struct Unreadable: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// Minimal TOML reader: key paths, boolean values and the strings at paths `keep` asks for;
/// every other value is skipped. Anything it does not understand is an error.
struct MiniTOML {
    struct Entry {
        let path: [String]
        let flag: Bool?
        /// A kept string, or the strings of a kept array.
        var strings: [String]? = nil
        /// A top-level assignment only: scalar offsets of its key and of its value.
        var at: (key: Int, value: Range<Int>)? = nil
    }

    private let c: [Unicode.Scalar]
    private var i = 0
    private var entries: [Entry] = []
    private var keep: ([String]) -> Bool = { _ in false }

    private init(_ text: String) { c = Array(text.unicodeScalars) }

    static func read(_ text: String, keep: @escaping ([String]) -> Bool = { _ in false }) throws -> [Entry] {
        var p = MiniTOML(text)
        p.keep = keep
        try p.document()
        return p.entries
    }

    private var peek: Unicode.Scalar? { i < c.count ? c[i] : nil }

    private func fail() -> Unreadable {
        let line = 1 + c[..<min(i, c.count)].filter { $0 == "\n" }.count
        return Unreadable("TOML not understood at line \(line)")
    }

    private mutating func eat(_ s: Unicode.Scalar) -> Bool {
        guard peek == s else { return false }
        i += 1
        return true
    }

    private mutating func expect(_ s: Unicode.Scalar) throws {
        if !eat(s) { throw fail() }
    }

    private mutating func space() {
        while peek == " " || peek == "\t" || peek == "\r" { i += 1 }
    }

    private mutating func comment() {
        if peek == "#" { while let s = peek, s != "\n" { i += 1 } }
    }

    private mutating func trivia() {
        while true {
            space()
            comment()
            if !eat("\n") { return }
        }
    }

    private mutating func endLine() throws {
        space()
        comment()
        if peek != nil { try expect("\n") }
    }

    private mutating func document() throws {
        var table: [String] = []
        while true {
            trivia()
            guard peek != nil else { return }
            if eat("[") {
                let array = eat("[")
                table = try keyPath()
                try expect("]")
                if array { try expect("]") }
                entries.append(Entry(path: table, flag: nil))
            } else {
                let start = i
                let key = try keyPath()
                try expect("=")
                space()
                let from = i
                try value(table + key, depth: 0)
                if table.isEmpty, !entries.isEmpty {
                    var to = i
                    while to > from, c[to - 1] == " " || c[to - 1] == "\t" || c[to - 1] == "\r" { to -= 1 }
                    entries[entries.count - 1].at = (start, from..<to)
                }
            }
            try endLine()
        }
    }

    private mutating func keyPath() throws -> [String] {
        var path: [String] = []
        repeat {
            space()
            if peek == "\"" || peek == "'" {
                path.append(try string())
            } else {
                var k = String.UnicodeScalarView()
                while let s = peek, s.isASCII, CharacterSet.alphanumerics.contains(s) || s == "_" || s == "-" {
                    k.append(s)
                    i += 1
                }
                if k.isEmpty { throw fail() }
                path.append(String(k))
            }
            space()
        } while eat(".")
        return path
    }

    private mutating func string() throws -> String {
        let q = c[i]
        let triple = i + 2 < c.count && c[i + 1] == q && c[i + 2] == q
        i += triple ? 3 : 1
        var out = String.UnicodeScalarView()
        // A newline right after the opening three quotes is not part of the string.
        if triple { _ = eat("\r"); _ = eat("\n") }
        while let s = peek {
            if s == q {
                if !triple {
                    i += 1
                    return String(out)
                }
                if i + 2 < c.count, c[i + 1] == q, c[i + 2] == q {
                    i += 3
                    // Up to two quotes may sit right before the closing three.
                    var extra = 0
                    while extra < 2, eat(q) { extra += 1 }
                    return String(out)
                }
            }
            if s == "\n", !triple { break }
            if s == "\\", q == "\"" {
                i += 1
                if i >= c.count { break }
                let named: [Unicode.Scalar: Unicode.Scalar] = ["n": "\n", "t": "\t", "r": "\r", "b": "\u{08}", "f": "\u{0C}"]
                if let u = named[c[i]] {
                    out.append(u)
                    i += 1
                    continue
                }
                let digits = c[i] == "u" ? 4 : c[i] == "U" ? 8 : 0
                if digits > 0, i + digits < c.count {
                    let hex = String(String.UnicodeScalarView(c[(i + 1)...(i + digits)]))
                    if let u = UInt32(hex, radix: 16).flatMap(Unicode.Scalar.init) {
                        out.append(u)
                        i += digits + 1
                        continue
                    }
                }
            }
            out.append(c[i])
            i += 1
        }
        throw fail()
    }

    /// `path` is nil inside arrays: nothing there is recorded.
    private mutating func value(_ path: [String]?, depth: Int) throws {
        if depth > 32 { throw fail() }
        var flag: Bool?
        var strings: [String]?
        let kept = path.map(keep) ?? false
        switch peek {
        case "\"", "'":
            let s = try string()
            if kept { strings = [s] }
        case "[":
            i += 1
            if kept { strings = [] }
            while true {
                trivia()
                if eat("]") { break }
                if kept, peek == "\"" || peek == "'" {
                    let s = try string()
                    strings?.append(s)
                } else {
                    try value(nil, depth: depth + 1)
                }
                trivia()
                if !eat(",") {
                    try expect("]")
                    break
                }
            }
        case "{":
            i += 1
            trivia()
            if eat("}") { break }
            while true {
                trivia()
                let key = try keyPath()
                try expect("=")
                space()
                try value(path.map { $0 + key }, depth: depth + 1)
                trivia()
                if !eat(",") {
                    try expect("}")
                    break
                }
                trivia()
                if eat("}") { break }
            }
        default:
            var word = String.UnicodeScalarView()
            while let s = peek, !",]}#\n\r".unicodeScalars.contains(s) {
                word.append(s)
                i += 1
            }
            let w = String(word).trimmingCharacters(in: .whitespaces)
            if w == "true" || w == "false" {
                flag = w == "true"
            } else if w.wholeMatch(of: /[+-]?(inf|nan)|[+-]?[0-9][0-9A-Za-z_+\-.: ]*/) == nil {
                throw fail()
            }
            if kept, flag == nil { strings = [w] }
        }
        if let path { entries.append(Entry(path: path, flag: flag, strings: strings)) }
    }
}

/// Minimal YAML reader: the top-level key names of a block mapping.
enum MiniYAML {
    static func topKeys(_ text: String) throws -> [String] {
        var keys: [String] = []
        var open = false // the last key takes an indented block
        for (n, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : String(raw)
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") || (t == "---" && keys.isEmpty) { continue }
            let bad = Unreadable("YAML not understood at line \(n + 1)")
            if line.hasPrefix(" ") || (line.hasPrefix("- ") || line == "-") {
                if !open { throw bad }
                continue
            }
            guard let m = line.wholeMatch(of: /([A-Za-z0-9_][A-Za-z0-9_.\-]*|"[^"\\]*"|'[^']*'):([ \t]+.*)?/)
            else { throw bad }
            keys.append(String(m.1).trimmingCharacters(in: CharacterSet(charactersIn: "\"'")))
            var v = String(m.2 ?? "").trimmingCharacters(in: .whitespaces)
            if v.hasPrefix("#") { v = "" }
            open = v.isEmpty || v.hasPrefix("|") || v.hasPrefix(">")
            if let f = v.first, !open {
                let closers: [Character: Character] = ["[": "]", "{": "}", "\"": "\"", "'": "'"]
                if "&*!%@`".contains(f) { throw bad }
                if let close = closers[f] {
                    let body = v.replacing(/[ \t]+#[^"'\]}]*$/, with: "")
                    if body.count < 2 || body.last != close { throw bad }
                }
            }
        }
        return keys
    }
}
