import Foundation

// Value snapshots of one agent session. Everything here is `Sendable`; later changes only add.
//
//   let inspector = SessionInspector(file: url, agent: .claude)        // actor, does no I/O yet
//   let summary = await inspector.refresh()                            // reads only what was appended
//   await inspector.trace(conversation:)  -> InspectTrace
//   await inspector.steps(conversation:)  -> [InspectStep]
//   await inspector.stepContent(_:conversation:) -> InspectStepContent?  // full input/output, from disk
//   await inspector.prompt(conversation:) -> InspectPrompt
//   await inspector.context(conversation:) -> InspectContext
//   await inspector.entries(conversation:) -> [InspectEntry]
//   await inspector.entryJSON(_:conversation:) -> String?               // pretty, masked, from disk
//
// `conversation` is `InspectConversation.id`; "main" is the session file itself.

public enum InspectAgent: String, Sendable, Codable, CaseIterable { case claude, codex, pi, omp }

public enum InspectState: String, Sendable { case running, idle, done, failed }

public struct InspectTokens: Sendable, Equatable {
    /// Input tokens that were not read from or written to the cache.
    public var input = 0
    public var output = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    /// The part of `cacheWrite` kept for one hour (Claude), priced higher.
    public var cacheWrite1h = 0
    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, cacheWrite1h: Int = 0) {
        (self.input, self.output, self.cacheRead, self.cacheWrite, self.cacheWrite1h) = (input, output, cacheRead, cacheWrite, cacheWrite1h)
    }
    /// Everything the model was sent.
    public var totalInput: Int { input + cacheRead + cacheWrite }
    /// 0...1; nil when nothing was sent.
    public var cacheHit: Double? { totalInput > 0 ? Double(cacheRead) / Double(totalInput) : nil }
    public static func + (a: InspectTokens, b: InspectTokens) -> InspectTokens {
        InspectTokens(input: a.input + b.input, output: a.output + b.output, cacheRead: a.cacheRead + b.cacheRead,
                      cacheWrite: a.cacheWrite + b.cacheWrite, cacheWrite1h: a.cacheWrite1h + b.cacheWrite1h)
    }
}

public struct InspectCost: Sendable, Equatable {
    public enum Source: String, Sendable {
        /// The agent wrote the cost into the session file.
        case recorded
        /// Computed from `InspectPrices` (dated, from the vendor's pricing page).
        case priceTable
    }
    public var usd: Double
    public var source: Source
    public init(usd: Double, source: Source) { (self.usd, self.source) = (usd, source) }
}

public struct InspectConversation: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var model: String?
    public var state: InspectState
    public var lastActivity: Date?
    /// nil for the main conversation.
    public var parent: String?
    public var file: URL
}

public struct InspectFile: Sendable, Equatable {
    public var url: URL
    public var bytes: Int
}

public struct InspectModelUsage: Sendable, Equatable {
    public var model: String
    public var calls: Int
    public var tokens: InspectTokens
    /// nil when any of the calls has no known price.
    public var cost: InspectCost?
}

public struct InspectOverview: Sendable, Equatable {
    public var sessionID: String?
    public var agent: InspectAgent
    public var model: String?
    public var effort: String?
    public var provider: String?
    public var location: String?
    public var branch: String?
    /// The agent's own version, when the session file records it.
    public var version: String?
    public var started: Date?
    public var lastActivity: Date?
    public var files: [InspectFile]
    /// All conversations together.
    public var usage: [InspectModelUsage]
}

public struct InspectSummary: Sendable, Equatable {
    public var conversations: [InspectConversation]
    public var overview: InspectOverview
    public var tasks: InspectTasks
    /// The main conversation's latest step, one masked line.
    public var latestStep: String?
}

public struct InspectSpan: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case model, tool }
    public var id: Int
    public var kind: Kind
    /// Model id or tool name.
    public var name: String
    public var start: Date?
    /// Seconds; nil while running or when the file does not say.
    public var duration: Double?
    /// 0, or 1 for calls made inside another tool call.
    public var depth: Int
    public var isError: Bool
    /// Model calls only.
    public var tokens: InspectTokens?
    public var cost: InspectCost?
    /// The `InspectStep` of a tool call.
    public var stepID: Int?
}

public struct InspectRun: Sendable, Equatable, Identifiable {
    public var id: Int
    /// First line of the user's prompt, masked.
    public var title: String
    public var start: Date?
    public var duration: Double?
    public var spans: [InspectSpan]
    public var tokens: InspectTokens
    /// nil when a model call in the run has no known price.
    public var cost: InspectCost?
}

public struct InspectContextPoint: Sendable, Equatable {
    public var time: Date?
    public var model: String
    public var input: Int
    public var cached: Int
}

public struct InspectTotals: Sendable, Equatable {
    public var runs = 0
    public var modelCalls = 0
    public var toolCalls = 0
    public var errors = 0
    public var tokens = InspectTokens()
    public var cost: InspectCost?
}

public struct InspectTrace: Sendable, Equatable {
    public var totals: InspectTotals
    public var requests: [InspectContextPoint]
    public var runs: [InspectRun]
}

public struct InspectStep: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case thought, command, read, edit, search, write, ask, subagent, tool }
    public var id: Int
    public var kind: Kind
    /// "Ran a command", "Read", "Thought", or the tool's name.
    public var title: String
    /// One line, masked.
    public var detail: String
    public var start: Date?
    public var duration: Double?
    public var isError: Bool
    public var running: Bool
    /// The run (prompt) it belongs to, an index into `InspectTrace.runs`; nil before any prompt.
    public var turn: Int?
}

public struct InspectStepContent: Sendable, Equatable {
    public var input: String
    public var output: String?
}

public struct InspectPromptPart: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case system, instructions, skills, mcp, tool, context }
    public var id: String
    public var kind: Kind
    public var name: String
    /// Masked.
    public var text: String
    public var estimatedTokens: Int
}

public struct InspectPrompt: Sendable, Equatable {
    /// True when the file does not hold the prompt as sent: the parts are what can be known.
    public var estimated: Bool
    /// What is not recorded, in plain words.
    public var note: String
    public var sections: [InspectPromptPart]
    public var tools: [InspectPromptPart]
}

public struct InspectMessage: Sendable, Equatable, Identifiable {
    public enum Role: String, Sendable { case system, user, assistant, toolResult }
    /// 1-based position.
    public var id: Int
    public var role: Role
    public var tool: String?
    public var estimatedTokens: Int
}

public struct InspectContext: Sendable, Equatable {
    /// Estimates, 4 characters a token, since the last compaction.
    public var system, tools, user, assistant, toolResults: Int
    public var messages: [InspectMessage]
    /// The provider's numbers for the last request.
    public var lastRequest: InspectContextPoint?
    public var lastTokens: InspectTokens?
    /// nil when the file does not say.
    public var window: Int?
}

public struct InspectTodo: Sendable, Equatable, Identifiable {
    public var id: String
    public var text: String
    /// "pending", "in_progress", "completed" or the agent's own word.
    public var status: String
    /// The heading the agent put it under (omp's phases).
    public var phase: String?

    public var isDone: Bool { ["completed", "done", "abandoned", "dropped", "cancelled"].contains(status) }
}

public struct InspectLive: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case shell, subagent }
    public var id: String
    public var kind: Kind
    public var title: String
    public var since: Date?
}

public struct InspectTasks: Sendable, Equatable {
    public var todos: [InspectTodo] = []
    public var live: [InspectLive] = []
}

public struct InspectEntry: Sendable, Equatable, Identifiable {
    /// 1-based line number in the file.
    public var id: Int
    public var type: String
    public var role: String?
    public var bytes: Int
}
