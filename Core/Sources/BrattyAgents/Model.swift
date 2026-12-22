import Foundation

// Value types of the agent inventory. They hold names, paths and key names only: MCP env values,
// headers, commands, arguments and URLs are never copied into them.

public enum AgentID: String, CaseIterable, Sendable, Identifiable {
    case claude, codex, omp, pi
    public var id: String { rawValue }
}

public enum ItemKind: String, CaseIterable, Sendable, Identifiable {
    case settings, mcp, plugin, agent, skill, hook
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .settings: return "Settings"
        case .mcp: return "MCP servers"
        case .plugin: return "Plugins and extensions"
        case .agent: return "Agents"
        case .skill: return "Skills"
        case .hook: return "Hook events"
        }
    }
}

public struct AgentItem: Sendable, Hashable, Identifiable {
    public let agent: AgentID
    public let kind: ItemKind
    public let name: String
    /// The file (or SKILL.md) that defines the item.
    public let path: String
    public let isSymlink: Bool
    /// The real path when the item is reached through a symlink.
    public let linkTarget: String?
    /// One line: a description, a masked command or URL, or where a plugin comes from.
    public var detail: String = ""
    /// A `.hook` item of claude or codex: the one handler it stands for.
    public var hook: HookEntry? = nil
    /// Set when the asset library deployed this item.
    public var libraryID: LibraryID? = nil
    /// The shelf record of an item that is switched off by being put away.
    var shelf: String? = nil
    /// nil where the item has no on/off state.
    public var enabled: Bool?
    /// Key names only (settings keys, MCP env and header names).
    public var keys: [String]
    public var id: String { "\(agent.rawValue)|\(kind.rawValue)|\(name)|\(path)" + (hook.map { "|" + $0.id } ?? "") + (shelf.map { "|" + $0 } ?? "") }
}

public struct AgentIssue: Sendable, Hashable, Identifiable {
    public let path: String
    public let message: String
    public var id: String { path + "|" + message }
}

public struct AgentInventory: Sendable {
    public let agent: AgentID
    public var items: [AgentItem] = []
    public var issues: [AgentIssue] = []
    public init(agent: AgentID) { self.agent = agent }
    public func items(_ kind: ItemKind) -> [AgentItem] { items.filter { $0.kind == kind } }
}

/// User-level locations, from an environment (`HOME`, `CLAUDE_CONFIG_DIR`, `CODEX_HOME`).
public struct AgentRoots: Sendable {
    public let home: String
    public let claudeDir: String
    public let claudeJSON: String
    public let codexDir: String
    /// Where what is switched off waits to be switched on again.
    public let shelf: String

    public init(environment env: [String: String] = ProcessInfo.processInfo.environment) {
        func set(_ k: String) -> String? {
            env[k].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true).path }
        }
        let h = set("HOME") ?? NSHomeDirectory()
        home = h
        claudeDir = set("CLAUDE_CONFIG_DIR") ?? h + "/.claude"
        claudeJSON = (set("CLAUDE_CONFIG_DIR") ?? h) + "/.claude.json"
        codexDir = set("CODEX_HOME") ?? h + "/.codex"
        shelf = (set("BRATTY_STATE_DIR") ?? h + "/Library/Application Support/bratty") + "/shelf"
    }

    /// The file `mcp add` of this agent writes, where Bratty offers it.
    public func mcpFile(_ agent: AgentID) -> String? {
        switch agent {
        case .claude: return claudeJSON
        case .codex: return codexDir + "/config.toml"
        case .omp, .pi: return nil
        }
    }
}
