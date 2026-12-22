import Foundation
import Observation

// What the Steps and Session info pages draw. Plain values: an adapter fills them from the
// reader (BrattyInspect); a nil or empty part means the agent does not record it.

public struct StepItem: Identifiable, Sendable, Hashable {
    public enum Kind: String, CaseIterable, Sendable {
        case prompt, thought, script, command, file, search, subagent, reply, other
        var title: String {
            switch self {
            case .prompt: "Prompts"
            case .thought: "Thoughts"
            case .script: "Scripts"
            case .command: "Commands"
            case .file: "Files"
            case .search: "Searches"
            case .subagent: "Subagents"
            case .reply: "Replies"
            case .other: "Other"
            }
        }
        var symbol: String {
            switch self {
            case .prompt: "person"
            case .thought: "sparkles"
            case .script: "chevron.left.forwardslash.chevron.right"
            case .command: "terminal"
            case .file: "doc.text"
            case .search: "magnifyingglass"
            case .subagent: "person.2"
            case .reply: "text.bubble"
            case .other: "wrench.and.screwdriver"
            }
        }
    }

    public let id: String
    public var kind: Kind
    public var title: String
    public var detail: String
    public var duration: Double?
    public var input: String
    public var output: String
    public var failed: Bool
    /// The turn this step belongs to; nil: there is no place in the terminal to jump to.
    public var turn: Int?

    public init(id: String, kind: Kind, title: String, detail: String, duration: Double? = nil,
                input: String = "", output: String = "", failed: Bool = false, turn: Int? = nil) {
        (self.id, self.kind, self.title, self.detail, self.duration) = (id, kind, title, detail, duration)
        (self.input, self.output, self.failed, self.turn) = (input, output, failed, turn)
    }
}

public struct SessionInfo: Sendable {
    public struct Conversation: Identifiable, Sendable {
        public var id: String
        public var name: String
        public var model: String
        public var state: String
        public var lastActivity: Date?
        public init(id: String, name: String, model: String, state: String, lastActivity: Date?) {
            (self.id, self.name, self.model, self.state, self.lastActivity) = (id, name, model, state, lastActivity)
        }
    }
    public struct StoredFile: Sendable {
        public var name: String
        public var bytes: Int
        public init(name: String, bytes: Int) { (self.name, self.bytes) = (name, bytes) }
    }
    public struct Usage: Sendable {
        public var model: String
        public var input, output, cacheRead, cacheWrite: Int
        public var cost: Double?
        public init(model: String, input: Int, output: Int, cacheRead: Int, cacheWrite: Int, cost: Double?) {
            (self.model, self.input, self.output, self.cacheRead, self.cacheWrite, self.cost) =
                (model, input, output, cacheRead, cacheWrite, cost)
        }
    }
    public struct Process: Sendable {
        public var pid: Int
        public var name: String
        public var uptime: Double
        public var cpu: Double
        public var memory: Int
        public init(pid: Int, name: String, uptime: Double, cpu: Double, memory: Int) {
            (self.pid, self.name, self.uptime, self.cpu, self.memory) = (pid, name, uptime, cpu, memory)
        }
    }
    /// One model or tool call of a run; `start` is seconds from the run's start.
    public struct Span: Identifiable, Sendable {
        public var id: String
        public var name: String
        public var start, duration: Double
        public var isModel: Bool
        public var depth: Int
        public init(id: String, name: String, start: Double, duration: Double, isModel: Bool, depth: Int = 0) {
            (self.id, self.name, self.start, self.duration, self.isModel, self.depth) = (id, name, start, duration, isModel, depth)
        }
    }
    public struct Run: Identifiable, Sendable {
        public var id: String
        public var prompt: String
        public var summary: String
        public var spans: [Span]
        public init(id: String, prompt: String, summary: String, spans: [Span]) {
            (self.id, self.prompt, self.summary, self.spans) = (id, prompt, summary, spans)
        }
    }
    public struct Request: Sendable {
        public var input, cached: Int
        public init(input: Int, cached: Int) { (self.input, self.cached) = (input, cached) }
    }
    public struct Sized: Identifiable, Sendable {
        public var id: String
        public var name: String
        public var tokens: Int
        public var text: String
        public init(name: String, tokens: Int, text: String) {
            (self.id, self.name, self.tokens, self.text) = (name, name, tokens, text)
        }
    }
    public struct Message: Sendable {
        public var role, tool: String
        public var tokens: Int
        public init(role: String, tool: String, tokens: Int) { (self.role, self.tool, self.tokens) = (role, tool, tokens) }
    }
    public struct LastRequest: Sendable {
        public var started: Date?
        public var model: String
        public var input, cacheRead, cacheWrite, output: Int
        public init(started: Date?, model: String, input: Int, cacheRead: Int, cacheWrite: Int, output: Int) {
            (self.started, self.model, self.input, self.cacheRead, self.cacheWrite, self.output) =
                (started, model, input, cacheRead, cacheWrite, output)
        }
    }
    public struct Task: Identifiable, Sendable {
        public var id: String
        public var title, state, detail: String
        public init(id: String, title: String, state: String, detail: String = "") {
            (self.id, self.title, self.state, self.detail) = (id, title, state, detail)
        }
    }
    public struct Record: Identifiable, Sendable {
        public var id: String
        public var title, kind, json: String
        public init(id: String, title: String, kind: String = "", json: String) {
            (self.id, self.title, self.kind, self.json) = (id, title, kind, json)
        }
    }

    public var agent = ""
    public var sessionID = ""
    public var model = ""
    public var provider = ""
    public var location = ""
    public var branch = ""
    public var version = ""
    public var started: Date?
    public var conversations: [Conversation] = []
    public var folder = ""
    public var files: [StoredFile] = []
    public var usage: [Usage] = []
    public var processes: [Process] = []
    public var errors = 0
    public var runs: [Run] = []
    public var requests: [Request] = []
    public var systemSections: [Sized] = []
    public var tools: [Sized] = []
    public var messages: [Message] = []
    public var lastRequest: LastRequest?
    public var liveTasks: [Task] = []
    public var shells: [Task] = []
    public var subagents: [Task] = []
    public var todos: [Task] = []
    public var documents: [Record] = []
    public var entries: [Record] = []

    public init() {}
}

@MainActor @Observable public final class InspectorModel {
    public var state: InspectorState = .noSession
    public var info = SessionInfo()
    public var steps: [StepItem] = []
    public var conversation = ""
    /// Reread (the refresh button, and a picked conversation).
    @ObservationIgnored public var reload: () -> Void = {}
    @ObservationIgnored public var jump: ((Int) -> Void)?
    /// Full input and output of one step, read when its row is opened.
    @ObservationIgnored public var stepContent: ((String) async -> (String, String))?
    /// The JSON of one entry, read when its row is opened.
    @ObservationIgnored public var entryJSON: ((String) async -> String)?

    func open(step id: String) {
        guard let stepContent, let step = steps.first(where: { $0.id == id }), step.input.isEmpty else { return }
        _Concurrency.Task {
            let (input, output) = await stepContent(id)
            guard let i = steps.firstIndex(where: { $0.id == id }) else { return }
            (steps[i].input, steps[i].output) = (input, output)
        }
    }
    public init() {}
}
