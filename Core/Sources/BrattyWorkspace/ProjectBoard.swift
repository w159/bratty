import BrattyPrivateFile
import BrattyProjects
import Darwin
import Foundation

public struct AgentTodo: Equatable, Sendable {
    public var title: String
    public var state: ProjectTask.State
    public var session: String
    public var index: Int

    public init(title: String, state: ProjectTask.State, session: String, index: Int) {
        self.title = title
        self.state = state
        self.session = session
        self.index = index
    }
}

public struct BoardItem: Identifiable, Equatable, Sendable {
    public enum Source: Hashable, Sendable {
        case task(UUID)
        case agent(session: String, index: Int)
        /// `path` relative to the folder; `line` from 1.
        case file(path: String, line: Int)
    }

    public var id: Source { source }
    public var source: Source
    public var title: String
    public var state: ProjectTask.State
    public var editable: Bool
    /// The whole file as it was read: a write is refused when it differs.
    var seen: Data?
}

public enum BoardTarget: Equatable, Sendable {
    case tasks, file(String)
}

public enum BoardError: Error, Equatable, LocalizedError {
    case changed, readOnly, invalid(String)

    public var errorDescription: String? {
        switch self {
        case .changed: "The file changed since it was read. Reload and try again."
        case .readOnly: "This item belongs to an agent session."
        case .invalid(let why): why
        }
    }
}

/// Open work for one folder: Bratty's tasks, agents' to-dos and unchecked boxes in the plan files.
public struct ProjectBoard: Sendable {
    public static let files = ["TODO.md", "ROADMAP.md", "docs/ROADMAP.md"]
    private static let sizeCap = 1 << 20

    private let folder: String
    private let store: ProjectStore

    public init(folder: URL, store: ProjectStore) {
        self.folder = folder.standardizedFileURL.path
        self.store = store
    }

    public func load(agent todos: [AgentTodo] = []) throws -> [BoardItem] {
        var out = try store.load().tasks
            .filter { $0.state != .done && $0.repo.map { ($0 as NSString).standardizingPath } == folder }
            .map { BoardItem(source: .task($0.id), title: $0.title, state: $0.state, editable: true) }
        out += todos.filter { $0.state != .done }.map {
            BoardItem(source: .agent(session: $0.session, index: $0.index), title: $0.title, state: $0.state, editable: false)
        }
        for name in Self.files {
            guard let data = read(name), let text = String(data: data, encoding: .utf8) else { continue }
            var fenced = false
            for (i, line) in Self.lines(text).enumerated() {
                let trimmed = line.drop { $0 == " " || $0 == "\t" }
                if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { fenced.toggle() }
                guard !fenced, let box = Self.box(line) else { continue }
                out.append(BoardItem(source: .file(path: name, line: i + 1), title: String(line[box.upperBound...]),
                                     state: .todo, editable: true, seen: data))
            }
        }
        return out
    }

    public func tick(_ item: BoardItem) throws {
        switch item.source {
        case .agent: throw BoardError.readOnly
        case .task(let id):
            try change(task: id) {
                $0.state = .done
                $0.finishedAt = Date()
            }
        case let .file(path, line):
            try rewrite(path, line: line, item: item) { text, box in
                text.replacingCharacters(in: box, with: text[box].replacingOccurrences(of: "[ ]", with: "[x]"))
            }
        }
    }

    public func edit(_ item: BoardItem, title: String) throws {
        let title = try Self.clean(title)
        switch item.source {
        case .agent: throw BoardError.readOnly
        case .task(let id): try change(task: id) { $0.title = title }
        case let .file(path, line):
            try rewrite(path, line: line, item: item) { text, box in String(text[..<box.upperBound]) + title }
        }
    }

    public func add(_ title: String, to target: BoardTarget) throws {
        let title = try Self.clean(title)
        switch target {
        case .tasks:
            var state = try store.load()
            state.tasks.append(ProjectTask(repo: folder, title: title))
            try store.save(state)
        case .file(let name):
            guard Self.files.contains(name) else { throw BoardError.invalid("Not a plan file.") }
            let url = try url(name)
            var st = stat()
            var text = ""
            if lstat(url.path, &st) == 0 {
                guard let data = read(name), let old = String(data: data, encoding: .utf8) else {
                    throw BoardError.invalid("\(name) cannot be read.")
                }
                text = old
            } else {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            let newline = text.utf8.contains(13) ? "\r\n" : "\n"
            if !text.isEmpty && text.utf8.last != 10 { text += newline }
            text += "- [ ] \(title)\(newline)"
            try PrivateFile.replace(url, Data(text.utf8), mode: PrivateFile.mode(of: url.path) ?? 0o644)
        }
    }

    private func change(task id: UUID, _ body: (inout ProjectTask) -> Void) throws {
        var state = try store.load()
        guard let i = state.tasks.firstIndex(where: { $0.id == id }) else { throw BoardError.changed }
        body(&state.tasks[i])
        try store.save(state)
    }

    private func rewrite(_ name: String, line: Int, item: BoardItem,
                         _ body: (String, Range<String.Index>) -> String) throws {
        let url = try url(name)
        guard let data = read(name), data == item.seen, let text = String(data: data, encoding: .utf8) else {
            throw BoardError.changed
        }
        // Split on the "\n" byte and put a "\r" back, so every other line keeps its bytes.
        var parts = text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        guard line >= 1, line <= parts.count else { throw BoardError.changed }
        let returns = parts[line - 1].unicodeScalars.last == "\r"
        let old = returns ? String(parts[line - 1].unicodeScalars.dropLast()) : parts[line - 1]
        guard let box = Self.box(old) else { throw BoardError.changed }
        parts[line - 1] = body(old, box) + (returns ? "\r" : "")
        try PrivateFile.replace(url, Data(parts.joined(separator: "\n").utf8),
                                mode: PrivateFile.mode(of: url.path) ?? 0o644)
    }

    /// Inside the folder through real folders only: a link never leads a write outside.
    private func url(_ name: String) throws -> URL {
        var at = folder
        for part in name.split(separator: "/") {
            at += "/" + part
            var st = stat()
            if lstat(at, &st) == 0, st.st_mode & S_IFMT == S_IFLNK { throw BoardError.invalid("\(name) is a link.") }
        }
        return URL(fileURLWithPath: at)
    }

    private func read(_ name: String) -> Data? {
        guard let url = try? url(name) else { return nil }
        var st = stat()
        guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= Self.sizeCap else { return nil }
        return try? Data(contentsOf: url)
    }

    private static func lines(_ text: String) -> [String] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map {
            String($0.last == "\r" ? $0.dropLast() : $0)
        }
    }

    /// "  - [ ] ", up to where the title starts.
    private static func box(_ line: String) -> Range<String.Index>? {
        line.range(of: #"^[ \t]*[-*+] \[ \] +(?=\S)"#, options: .regularExpression)
    }

    private static func clean(_ title: String) throws -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !title.unicodeScalars.contains(where: CharacterSet.newlines.contains) else {
            throw BoardError.invalid("A title is one line of text.")
        }
        return title
    }
}
