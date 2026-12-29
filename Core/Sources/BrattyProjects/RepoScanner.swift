import Darwin
import Foundation

/// The user's rules for folders to leave out. Three forms, upper and lower case the same:
/// `_archive`, `*-old`: a folder of that name at any level;
/// `Agentic/_archive`, `/Repos`, `Web/**/old`: a path below the watched folder (or a full path), `*`
/// stays inside one folder, `**` crosses them;
/// `/pattern/`: a regular expression, looked for in the path below the watched folder.
/// A match leaves out the folder and all below it.
public struct FolderRules: Sendable {
    private enum Test: Sendable { case name(NSRegularExpression), path(NSRegularExpression), search(NSRegularExpression) }
    private let tests: [Test]

    public init(_ rules: [String]) { tests = rules.compactMap(Self.test) }

    /// Why the rule cannot be used; nil: it can.
    public static func problem(_ rule: String) -> String? {
        let rule = rule.trimmingCharacters(in: .whitespaces)
        if rule.allSatisfy({ $0 == "/" }) { return "Type a folder name, a path or a /pattern/." }
        return test(rule) == nil ? "This is not a valid regular expression." : nil
    }

    public func excludes(_ path: String, below root: String) -> Bool {
        guard path.hasPrefix(root + "/") else { return false }
        let relative = String(path.dropFirst(root.count + 1)), full = String(path.dropFirst())
        let name = (path as NSString).lastPathComponent
        return tests.contains { test in
            switch test {
            case .name(let r): Self.hit(r, name)
            case .path(let r): Self.hit(r, relative) || Self.hit(r, full)
            case .search(let r): Self.hit(r, relative)
            }
        }
    }

    private static func hit(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func test(_ rule: String) -> Test? {
        let rule = rule.trimmingCharacters(in: .whitespaces)
        func make(_ pattern: String) -> NSRegularExpression? {
            try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        }
        if rule.count > 2, rule.hasPrefix("/"), rule.hasSuffix("/") {
            return make(String(rule.dropFirst().dropLast())).map(Test.search)
        }
        let isPath = rule.contains("/") && rule.firstIndex(of: "/") != rule.index(before: rule.endIndex)
        let plain = (rule.hasPrefix("~/") ? NSHomeDirectory() + rule.dropFirst() : rule)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !plain.isEmpty else { return nil }
        // Glob to pattern: each special run between the parts taken literally.
        var pattern = "", rest = Substring(plain)
        while let c = rest.first {
            if rest.hasPrefix("**/") { pattern += "(.*/)?"; rest = rest.dropFirst(3)
            } else if rest.hasPrefix("**") { pattern += ".*"; rest = rest.dropFirst(2)
            } else {
                pattern += c == "*" ? "[^/]*" : c == "?" ? "[^/]" : NSRegularExpression.escapedPattern(for: String(c))
                rest = rest.dropFirst()
            }
        }
        return make("^\(pattern)$").map(isPath ? Test.path : Test.name)
    }
}

/// The repositories below a folder. Pruned while walking: dependency and build folders, hidden
/// folders, symlinks, what the rules leave out and the inside of a found repo are never opened.
public enum RepoScanner {
    private static let skipped: Set<String> = ["node_modules", "build", "vendor", "Pods", "DerivedData",
                                               "venv", "Library"]

    public static func find(in root: String, maxDepth: Int = 6, rules: FolderRules = FolderRules([])) -> [String] {
        var found: [String] = []
        let root = (root as NSString).standardizingPath
        func walk(_ path: String, depth: Int) {
            guard let dir = opendir(path) else { return }
            var folders: [String] = []
            var isRepo = false
            while let entry = readdir(dir) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) {
                    String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
                }
                if name == ".git" { isRepo = isRepo || self.isRepo(path + "/.git") }
                // Every hidden folder, .build, .venv and .cache among them.
                if name.hasPrefix(".") || skipped.contains(name) { continue }
                var type = Int32(entry.pointee.d_type)
                if type == DT_UNKNOWN {
                    var st = stat()
                    if lstat(path + "/" + name, &st) == 0, st.st_mode & S_IFMT == S_IFDIR { type = DT_DIR }
                }
                if type == DT_DIR { folders.append(name) }
            }
            closedir(dir)
            if isRepo {
                found.append(path)
            } else if depth < maxDepth {
                for name in folders where !rules.excludes(path + "/" + name, below: root) { walk(path + "/" + name, depth: depth + 1) }
            }
        }
        walk(root, depth: 0)
        return found.sorted()
    }

    /// A `.git` directory, or the `.git` file of a worktree (a submodule's points elsewhere).
    private static func isRepo(_ git: String) -> Bool {
        var st = stat()
        guard lstat(git, &st) == 0 else { return false }
        if st.st_mode & S_IFMT == S_IFDIR { return true }
        guard st.st_mode & S_IFMT == S_IFREG, st.st_size < 4096,
              let text = try? String(contentsOfFile: git, encoding: .utf8) else { return false }
        return text.hasPrefix("gitdir:") && text.contains("/worktrees/")
    }
}
