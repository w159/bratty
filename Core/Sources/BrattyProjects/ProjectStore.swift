import BrattyPrivateFile
import Foundation

public struct ProjectTask: Sendable, Codable, Identifiable, Equatable {
    public enum State: String, Sendable, Codable, CaseIterable {
        case todo, doing, done
    }

    public var id: UUID
    public var repo: String?
    public var title: String
    public var notes: String
    public var state: State
    public var createdAt: Date
    public var finishedAt: Date?
    public var session: String?

    public init(id: UUID = UUID(), repo: String? = nil, title: String, notes: String = "", state: State = .todo,
                createdAt: Date = Date(), finishedAt: Date? = nil, session: String? = nil) {
        self.id = id
        self.repo = repo
        self.title = title
        self.notes = notes
        self.state = state
        self.createdAt = createdAt
        self.finishedAt = finishedAt
        self.session = session
    }

    /// Missing fields get defaults, so an older or newer file still loads.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
                  repo: try c.decodeIfPresent(String.self, forKey: .repo),
                  title: try c.decodeIfPresent(String.self, forKey: .title) ?? "",
                  notes: try c.decodeIfPresent(String.self, forKey: .notes) ?? "",
                  state: try c.decodeIfPresent(String.self, forKey: .state).flatMap(State.init) ?? .todo,
                  createdAt: try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(),
                  finishedAt: try c.decodeIfPresent(Date.self, forKey: .finishedAt),
                  session: try c.decodeIfPresent(String.self, forKey: .session))
    }
}

public struct ProjectState: Sendable, Codable, Equatable {
    public var roots: [String]
    /// Repositories taken off the list by hand. Their files stay where they are.
    public var hidden: Set<String>
    /// Folders never looked into (`FolderRules`).
    public var exclude: [String]
    /// How many folders deep a root is searched.
    public var maxDepth: Int
    public static let depths = 1...10
    public var pinned: Set<String>
    public var tasks: [ProjectTask]
    public var autoFetch: Bool
    public var favoriteAgent: String

    public init(roots: [String] = [], hidden: Set<String> = [], pinned: Set<String> = [], tasks: [ProjectTask] = [],
                autoFetch: Bool = false, favoriteAgent: String = "claude", exclude: [String] = [], maxDepth: Int = 6) {
        self.exclude = exclude
        self.maxDepth = min(max(maxDepth, Self.depths.lowerBound), Self.depths.upperBound)
        self.roots = roots
        self.hidden = hidden
        self.pinned = pinned
        self.tasks = tasks
        self.autoFetch = autoFetch
        self.favoriteAgent = favoriteAgent
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(roots: try c.decodeIfPresent([String].self, forKey: .roots) ?? [],
                  hidden: try c.decodeIfPresent(Set<String>.self, forKey: .hidden) ?? [],
                  pinned: try c.decodeIfPresent(Set<String>.self, forKey: .pinned) ?? [],
                  tasks: try c.decodeIfPresent([ProjectTask].self, forKey: .tasks) ?? [],
                  autoFetch: try c.decodeIfPresent(Bool.self, forKey: .autoFetch) ?? false,
                  favoriteAgent: try c.decodeIfPresent(String.self, forKey: .favoriteAgent) ?? "claude",
                  exclude: try c.decodeIfPresent([String].self, forKey: .exclude) ?? [],
                  maxDepth: try c.decodeIfPresent(Int.self, forKey: .maxDepth) ?? 6)
    }
}

public struct ProjectStoreError: Error, LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }

    public init(message: String) { self.message = message }
}

public struct ProjectStore: Sendable {
    private let file: URL

    public init(file: URL) { self.file = file }

    public func load() throws -> ProjectState {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return ProjectState()
        }
        do {
            return try JSONDecoder().decode(ProjectState.self, from: data)
        } catch {
            // Moved, not overwritten by the next save: the tasks in it may be recoverable by hand.
            let stamp = Int(Date().timeIntervalSince1970)
            let name = "\(file.lastPathComponent).corrupt-\(UsageReport.day(Date()))-\(stamp)"
            try FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent(name))
            throw ProjectStoreError(message: "The projects file could not be read. It was kept as \(name).")
        }
    }

    public func save(_ state: ProjectState) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try PrivateFile.replace(file, encoder.encode(state), mode: 0o600)
    }
}
