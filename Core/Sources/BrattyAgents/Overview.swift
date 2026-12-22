import Foundation

// What each agent has, side by side. Reads only; rows hold names, never a definition's values.

public enum CellState: Sendable, Equatable {
    case present, missing, differs, notPossible
}

public struct OverviewRow: Sendable, Identifiable, Equatable {
    public let kind: ItemKind
    public let name: String
    public internal(set) var cells: [AgentID: CellState] = [:]
    /// Which version each holder has; equal numbers are the same content.
    public internal(set) var versions: [AgentID: Int] = [:]
    /// MCP only: equal numbers are the same server, on or off.
    var contents: [AgentID: Int] = [:]
    /// The agents this item can be copied from, and how it is named there.
    public internal(set) var choices: [AgentID: SyncChoice] = [:]
    /// Holders whose copy is managed by osprey.
    public internal(set) var osprey: Set<AgentID> = []
    public let id: String

    public var hasDifference: Bool { cells.values.contains { $0 == .missing || $0 == .differs } }

    public struct Move: Sendable, Hashable {
        public let from: AgentID
        public let to: AgentID
    }

    /// One source per distinct version.
    private var sources: [AgentID] {
        var seen: Set<Int> = []
        return AgentID.allCases.filter { a in choices[a] != nil && versions[a].map { seen.insert($0).inserted } == true }
    }

    public var copies: [Move] {
        AgentID.allCases.filter { cells[$0] == .missing }.flatMap { to in sources.map { Move(from: $0, to: to) } }
    }

    public var replacements: [Move] {
        AgentID.allCases.filter { versions[$0] != nil }.flatMap { to in
            sources.filter { (contents[$0] ?? versions[$0]) != (contents[to] ?? versions[to]) }.map { Move(from: $0, to: to) }
        }
    }
}

public struct AgentOverview: Sendable {
    public var rows: [OverviewRow] = []
    public var issues: [AgentIssue] = []
    public init() {}

    public static func read(roots: AgentRoots = AgentRoots()) -> AgentOverview {
        var out = AgentOverview()
        let inventories = Dictionary(uniqueKeysWithValues: AgentID.allCases.map { ($0, AgentScanner.scan($0, roots: roots)) })
        out.issues = AgentID.allCases.flatMap { inventories[$0]?.issues ?? [] }
        out.mcp(roots)
        out.skills(inventories, roots)
        out.agents(inventories, roots)
        out.hooks(roots)
        out.plugins(inventories)
        return out
    }

    /// The preview of one copy or replacement, by the sync planner.
    public static func transfer(_ row: OverviewRow, _ move: OverviewRow.Move, roots: AgentRoots = AgentRoots()) -> SyncPlan {
        guard let choice = row.choices[move.from] else { return SyncPlan() }
        return SyncPlanner.plan(source: move.from, targets: [move.to], choices: [choice],
                                replace: row.cells[move.to] != .missing, roots: roots)
    }

    /// Numbers the holders by equal content, and marks what is not the most common version.
    private static func fill<T>(_ row: inout OverviewRow, _ held: [AgentID: T], unable: Set<AgentID> = [],
                                same: (T, T) -> Bool) {
        var kinds: [T] = []
        var count: [Int: Int] = [:]
        for agent in AgentID.allCases {
            guard let value = held[agent] else { continue }
            let n = kinds.firstIndex { same($0, value) } ?? kinds.count
            if n == kinds.count { kinds.append(value) }
            row.versions[agent] = n
            count[n, default: 0] += 1
        }
        let common = count.keys.sorted().max { count[$0]! < count[$1]! }
        for agent in AgentID.allCases {
            if let n = row.versions[agent] { row.cells[agent] = n == common ? .present : .differs }
            else { row.cells[agent] = unable.contains(agent) ? .notPossible : .missing }
        }
    }

    private mutating func mcp(_ roots: AgentRoots) {
        var all: [AgentID: [String: MCPDefinition]] = [:]
        var unreadable: Set<AgentID> = []
        for agent in AgentID.allCases {
            do { all[agent] = try SyncPlanner.read(agent, roots) }
            catch {
                unreadable.insert(agent)
                let issue = AgentIssue(path: SyncPlanner.mcpPath(agent, roots), message: reason(error))
                if !issues.contains(where: { $0.path == issue.path }) { issues.append(issue) }
            }
        }
        for name in Set(all.values.flatMap(\.keys)).sorted() {
            var row = OverviewRow(kind: .mcp, name: AgentSecrets.mask(name), id: "mcp|\(name)")
            var held: [AgentID: MCPDefinition] = [:]
            for (agent, servers) in all {
                guard let d = servers[name] else { continue }
                held[agent] = d
                row.choices[agent] = .mcp(name)
                if inOsprey(SyncPlanner.mcpPath(agent, roots)) { row.osprey.insert(agent) }
            }
            Self.fill(&row, held, unable: unreadable) { $0.sameServer(as: $1) && $0.disabled == $1.disabled }
            var servers: [MCPDefinition] = []
            for agent in AgentID.allCases {
                guard let d = held[agent] else { continue }
                let n = servers.firstIndex { $0.sameServer(as: d) } ?? servers.count
                if n == servers.count { servers.append(d) }
                row.contents[agent] = n
            }
            rows.append(row)
        }
    }

    private mutating func skills(_ inventories: [AgentID: AgentInventory], _ roots: AgentRoots) {
        let names = Set(inventories.values.flatMap { $0.items(.skill).map(\.name) }).filter(plainName)
        for name in names.sorted() {
            var row = OverviewRow(kind: .skill, name: name, id: "skill|\(name)")
            var held: [AgentID: String] = [:]
            for agent in AgentID.allCases {
                guard let dir = SyncPlanner.readSkillDirs(agent, roots).first(where: { exists($0 + "/\(name)/SKILL.md") })
                else { continue }
                held[agent] = dir + "/" + name
                if SyncPlanner.sourceSkillDirs(agent, roots).contains(dir) { row.choices[agent] = .skill(name) }
                if inOsprey(dir + "/" + name + "/SKILL.md") { row.osprey.insert(agent) }
            }
            Self.fill(&row, held) { resolve($0) == resolve($1) || SkillFolder.same($0, $1) }
            rows.append(row)
        }
    }

    private mutating func agents(_ inventories: [AgentID: AgentInventory], _ roots: AgentRoots) {
        let names = Set(inventories.values.flatMap { $0.items(.agent).map(\.name) })
        for name in names.sorted() {
            var row = OverviewRow(kind: .agent, name: name, id: "agent|\(name)")
            var held: [AgentID: ManagePlanner.Definition] = [:]
            for agent in AgentID.allCases {
                guard let item = inventories[agent]?.items(.agent).first(where: { $0.name == name }) else { continue }
                let text = (try? fileText(item.path)) ?? nil
                var d = text.flatMap { try? ManagePlanner.parse($0, agent, fileName: name) }
                    // Not understood: equal only to the very same text.
                    ?? ManagePlanner.Definition(name: "", description: "", prompt: text ?? item.path)
                d.dropped = []
                held[agent] = d
                row.choices[agent] = .agent(name)
                if item.managedByOsprey { row.osprey.insert(agent) }
            }
            Self.fill(&row, held) { $0 == $1 }
            rows.append(row)
        }
    }

    /// A command hook is its event, matcher and command: it is there or it is not.
    private mutating func hooks(_ roots: AgentRoots) {
        var order: [String] = []
        var found: [String: [AgentID: HookEntry]] = [:]
        for agent in [AgentID.claude, .codex] {
            for e in ManagePlanner.hooks(agent, roots: roots) where e.isCommand && !e.isBratty {
                let key = [e.event, e.matcher ?? "", e.raw].joined(separator: "\u{0}")
                if found[key] == nil { order.append(key) }
                found[key, default: [:]][agent] = e
            }
        }
        for (n, key) in order.enumerated() {
            guard let held = found[key], let e = held.values.first else { continue }
            let title = e.event + (e.matcher.map { " [\($0)]" } ?? "") + ": " + e.command
            var row = OverviewRow(kind: .hook, name: title, id: "hook|\(n)|\(e.event)")
            var unable: Set<AgentID> = [.omp, .pi]
            for agent in [AgentID.claude, .codex] where !ManagePlanner.hookEvents(agent).contains(e.event) { unable.insert(agent) }
            for (agent, entry) in held {
                row.choices[agent] = .hook(entry.id)
                if let file = ManagePlanner.hooksFile(agent, roots), inOsprey(file) { row.osprey.insert(agent) }
            }
            Self.fill(&row, held, unable: unable) { _, _ in true }
            rows.append(row)
        }
    }

    /// Where each plugin, extension or package is installed. Nothing converts between agents.
    private mutating func plugins(_ inventories: [AgentID: AgentInventory]) {
        let names = Set(inventories.values.flatMap { $0.items(.plugin).map(\.name) })
        for name in names.sorted() {
            var row = OverviewRow(kind: .plugin, name: name, id: "plugin|\(name)")
            for agent in AgentID.allCases {
                let items = inventories[agent]?.items(.plugin).filter { $0.name == name } ?? []
                row.cells[agent] = items.isEmpty ? .missing : .present
                if items.contains(where: \.managedByOsprey) { row.osprey.insert(agent) }
            }
            rows.append(row)
        }
    }
}
