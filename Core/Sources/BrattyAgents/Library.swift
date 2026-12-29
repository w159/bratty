import Foundation

// The asset library: one folder of agents, skills, commands, hooks and MCP servers, a list of the
// active ones and a sync into each agent's home. Same folder and file formats as osprey.
// This file reads; LibraryPlans.swift builds the plans.

public enum LibraryTarget: String, CaseIterable, Sendable { case claude, codex, omp, pi, copilot, opencode, vscode, grok }
public enum LibraryKind: String, CaseIterable, Sendable {
    case agent, skill, command, hook, mcp
    /// Folder below assets and key in the registry.
    var plural: String { self == .mcp ? "mcp" : rawValue + "s" }
    var allowKey: String? { self == .agent ? "agentAllowlist" : self == .skill ? "skillAllowlist" : nil }
}
public struct LibraryID: Hashable, Sendable {
    public let kind: LibraryKind
    public let name: String
    /// The item an agent shows under `name` is this one, not an alias of it.
    public func isNamed(_ name: String) -> Bool { name == self.name || name == self.name + ".agent" }
    public init(kind: LibraryKind, name: String) { self.kind = kind; self.name = name }
}
/// `missing`: on in the list, not in the home. `extra`: the reverse. `changed`: edited by hand.
public enum LibraryState: Sendable { case on, off, missing, extra, changed, unsupported }
public struct LibraryItem: Identifiable, Sendable {
    public let id: LibraryID
    public let source: String
    public let detail: String
    public let states: [LibraryTarget: LibraryState]
}
public struct LibraryProblem: Identifiable, Sendable {
    public let message: String
    public let path: String
    public let fix: SyncPlan?
    public var id: String { path + "|" + message }
}

public struct AgentLibrary: Sendable {
    public let root: String

    /// The user's saved choice, else Bratty's own library. A folder that homes only link into is never adopted.
    public static func locate(roots: AgentRoots) -> AgentLibrary? {
        if let saved = try? String(contentsOfFile: choiceFile(roots), encoding: .utf8), isLibrary(saved) {
            return AgentLibrary(root: saved)
        }
        let own = defaultRoot(roots)
        return isLibrary(own) ? AgentLibrary(root: own) : nil
    }

    /// No space in it: scripts inside skills may not quote paths.
    public static func defaultRoot(_ roots: AgentRoots) -> String { roots.home + "/.config/bratty/library" }

    /// A library the agent homes link into. Only used to offer the move.
    public static func found(roots: AgentRoots) -> AgentLibrary? {
        let fm = FileManager.default
        for target in LibraryTarget.allCases {
            let home = TargetSpec(target, roots).home
            let dirs = [home, home + "/skills", home + "/agents", home + "/prompts"]
            for dir in dirs {
                let entries = (try? fm.contentsOfDirectory(atPath: dir))?.sorted() ?? []
                for path in [dir] + entries.map({ dir + "/" + $0 }) where isLink(path) {
                    var at = resolve(path)
                    while at.count > 1 {
                        if isLibrary(at) { return AgentLibrary(root: at) }
                        at = (at as NSString).deletingLastPathComponent
                    }
                }
            }
        }
        return nil
    }

    /// An osprey checkout: usable when chosen, and offered for the move.
    public var isShared: Bool { !exists(root + "/library.json") }

    public static func choose(_ root: String, roots: AgentRoots) throws {
        guard isLibrary(root) else { throw SyncError(message: "\(root) has no library config with a registry") }
        let file = choiceFile(roots)
        try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try root.write(toFile: file, atomically: true, encoding: .utf8)
    }

    private static func choiceFile(_ roots: AgentRoots) -> String {
        // Next to the shelf, so BRATTY_STATE_DIR counts the same way for both.
        (roots.shelf as NSString).deletingLastPathComponent + "/library"
    }

    static func configFile(_ root: String) -> String {
        root + (exists(root + "/library.json") ? "/library.json" : "/osprey.json")
    }

    static func isLibrary(_ root: String) -> Bool {
        guard let c = try? object(configFile(root)) else { return false }
        let registry = c["registryFile"] as? String ?? "registry/active.json"
        return FileManager.default.fileExists(atPath: root + "/" + registry)
    }

    /// The library item a path leads to: a source, a link to one, or a file rendered from one.
    public func owner(of path: String) -> LibraryID? { owners()(path) }

    /// `owner(of:)` for many paths: the library is read and its sources resolved once, not per path.
    func owners() -> (String) -> LibraryID? {
        guard let lib = try? Contents(root) else { return { _ in nil } }
        let sources = Dictionary(lib.assets.filter { $0.id.kind != .mcp }.map { (resolve($0.path), $0.id) },
                                 uniquingKeysWith: { first, _ in first })
        var rendered: [String: LibraryID] = [:]
        for d in lib.deployments where d["mode"] as? String != "symlink" {
            if let kind = LibraryKind.allCases.first(where: { $0.plural == d["cls"] as? String }),
               let id = d["id"] as? String, lib.asset(LibraryID(kind: kind, name: id)) != nil {
                rendered[entryPath(d["path"] as? String ?? "")] = LibraryID(kind: kind, name: id)
            }
        }
        return { path in
            var at = resolve(path)
            while at.count > 1 {
                if let id = sources[at] { return id }
                at = (at as NSString).deletingLastPathComponent
            }
            return rendered[entryPath(path)]
        }
    }

    public func items(roots: AgentRoots) -> [LibraryItem] {
        guard let lib = try? Contents(root) else { return [] }
        let specs = LibraryTarget.allCases.map { TargetSpec($0, roots) }
        return lib.assets.map { asset in
            var states: [LibraryTarget: LibraryState] = [:]
            for spec in specs { states[spec.target] = lib.state(asset, spec) }
            return LibraryItem(id: asset.id, source: asset.path, detail: asset.detail, states: states)
        }
    }

    /// Whether switching the item off or on in the library changes this very entry of the agent.
    func controls(_ id: LibraryID, _ agent: AgentID, entry: String, _ roots: AgentRoots, _ lib: Contents) -> Bool {
        guard let target = LibraryTarget(rawValue: agent.rawValue), let asset = lib.asset(id) else { return false }
        var lib = lib
        if !lib.managed(target) { lib.homeOnly[target] = [] }
        let spec = TargetSpec(target, roots)
        guard lib.supports(id.kind, spec) else { return false }
        let place = lib.placement(asset, spec)
        return entryPath(place.dest) == entryPath(entry) && [.ok, .stale].contains(lib.inspect(place))
    }

    /// The library can give this agent the item: a link to the one copy instead of a second one.
    public func canGive(_ id: LibraryID, to agent: AgentID, roots: AgentRoots) -> Bool { giver(roots)(id, agent) }

    /// `canGive` for many items: the library is read once.
    public func giver(_ roots: AgentRoots) -> (LibraryID, AgentID) -> Bool {
        guard let read = try? Contents(root) else { return { _, _ in false } }
        return { id, agent in
            guard let target = LibraryTarget(rawValue: agent.rawValue), let asset = read.asset(id), exists(asset.path) else { return false }
            var lib = read
            if !lib.managed(target) { lib.homeOnly[target] = [] }
            let spec = TargetSpec(target, roots)
            return lib.supports(id.kind, spec) && lib.inspect(lib.placement(asset, spec)) == .absent
        }
    }

    public func problems(roots: AgentRoots) -> [LibraryProblem] {
        let lib: Contents
        do { lib = try Contents(root) } catch {
            return [LibraryProblem(message: reason(error), path: root, fix: nil)]
        }
        var out: [LibraryProblem] = []
        func say(_ message: String, _ path: String, _ fix: SyncPlan? = nil) {
            out.append(LibraryProblem(message: message, path: path, fix: fix))
        }
        for asset in lib.assets where lib.listed(asset.id) && asset.id.kind != .mcp {
            if !exists(asset.path) { say("\(asset.id.name): the source is missing", asset.path, delete([asset.id], roots: roots)) }
            else if asset.id.kind == .skill && !exists(resolve(asset.path) + "/SKILL.md") {
                say("\(asset.id.name): the skill has no SKILL.md", asset.path)
            }
        }
        for target in LibraryTarget.allCases {
            for kind in [LibraryKind.agent, .skill] {
                for name in lib.allow(target, kind) ?? [] where !lib.listed(LibraryID(kind: kind, name: name)) {
                    say("\(target.rawValue): \(kind.allowKey!) names \(name), which is not in the registry", lib.configPath)
                }
            }
        }
        for item in items(roots: roots) {
            for (target, state) in item.states where state == .changed {
                say("\(target.rawValue): \(item.id.name) was changed by hand", item.source)
            }
        }
        return out
    }
}

func isLink(_ path: String) -> Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil }

/// A JSON object file; throws when it is missing or broken.
func object(_ path: String) throws -> [String: Any] {
    guard let text = try fileText(path) else { throw Unreadable("\(path) is missing") }
    guard let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    else { throw Unreadable("\(path) is not a JSON object") }
    return o
}

/// Where one agent keeps things. The table of osprey's targets.ts.
struct TargetSpec {
    let target: LibraryTarget
    let home: String
    /// Classes that get one link or rendered file per item.
    var selective: [LibraryKind] = []
    var commandsDir: String?
    var links: [(home: String, source: String)] = []
    var fanout: (homeDir: String, sourceDir: String, suffix: String)?
    /// Extension of rendered agent files; nil where agents are linked as they are.
    var render: String?
    var mcp: (file: String, key: String)?
    /// ~/.claude.json, which is what Claude Code reads for user servers; osprey writes only `mcp`.
    var userMCP: String?
    var mcpFiles: [String] { [mcp?.file, userMCP].compactMap { $0 } }

    init(_ target: LibraryTarget, _ roots: AgentRoots) {
        self.target = target
        let h = roots.home
        func same(_ names: [String]) -> [(String, String)] { names.map { ($0, $0) } }
        switch target {
        case .claude:
            home = roots.claudeDir
            selective = [.agent, .skill]
            commandsDir = "commands"
            links = same(["hooks", "rules", "scripts", "workflows", "extensions", "plans", "plugins", "context-mode",
                          "AGENTS.md", "CLAUDE.md"])
            mcp = (home + "/mcp/mcp.json", "mcpServers")
            userMCP = roots.claudeJSON
        case .codex:
            home = roots.codexDir
            selective = [.skill, .agent]
            links = [("prompts", "commands"), ("hooks", "hooks"), ("AGENTS.md", "AGENTS.md")]
            render = ".toml"
            mcp = (home + "/config.toml", "mcp_servers")
        case .copilot:
            home = h + "/.copilot"
            selective = [.skill, .agent]
            links = [("copilot-instructions.md", "AGENTS.md"), ("instructions", "instructions")]
            fanout = ("hooks", "hooks", ".json")
            render = ".agent.md"
            mcp = (home + "/mcp-config.json", "mcpServers")
        case .omp:
            home = h + "/.omp/agent"
            selective = [.agent, .skill]
            commandsDir = "commands"
            links = same(["AGENTS.md"])
            mcp = (home + "/mcp.json", "mcpServers")
        case .opencode:
            home = h + "/.config/opencode"
            selective = [.agent, .skill]
            links = same(["commands", "AGENTS.md"])
            mcp = (home + "/opencode.jsonc", "mcp")
        case .pi:
            home = h + "/.pi/agent"
            selective = [.agent, .skill]
            links = [("prompts", "commands"), ("AGENTS.md", "AGENTS.md")]
            mcp = (home + "/mcp.json", "mcpServers")
        case .vscode:
            home = h + "/Library/Application Support/Code/User"
            fanout = ("prompts", "instructions", ".instructions.md")
            mcp = (home + "/mcp.json", "servers")
        case .grok:
            home = h + "/.grok"
        }
    }
}

struct Asset {
    let id: LibraryID
    /// Below assets, as the registry writes it.
    let source: String
    let path: String
    let detail: String
    var tools: [String]?
    var displayName: String?
}

/// The library's files as read once. The texts are replaced to plan against a changed list.
struct Contents {
    let root: String
    var configText: String
    var registryText: String
    var mcpText: String?
    private(set) var config: [String: Any] = [:]
    private(set) var registry: [String: Any] = [:]
    private(set) var servers: [String: [String: Any]] = [:]
    private(set) var assets: [Asset] = []
    private var index: [LibraryID: Int] = [:]
    var deployments: [[String: Any]] = []
    /// Agents the list does not manage, whose home still leads into the library: what each is to have.
    /// Only their homes change; the list keeps leaving them out.
    var homeOnly: [LibraryTarget: Set<LibraryID>] = [:]

    var assetsDir: String { root + "/" + (config["assetsDir"] as? String ?? "assets") }
    var configPath: String { AgentLibrary.configFile(root) }
    var registryPath: String { root + "/" + (config["registryFile"] as? String ?? "registry/active.json") }
    var mcpPath: String { root + "/" + (config["mcpSource"] as? String ?? "assets/mcp/mcp.json") }
    var statePath: String {
        root + (exists(root + "/library.json") ? "/.state/deployments.json" : "/.osprey/state.json")
    }

    init(_ root: String) throws {
        self.root = root
        let file = AgentLibrary.configFile(root)
        configText = try fileText(file) ?? ""
        config = try object(file)
        registryText = ""
        guard let text = try fileText(registryPath) else { throw Unreadable("the registry \(registryPath) is missing") }
        registryText = text
        mcpText = try fileText(mcpPath)
        if exists(statePath) { deployments = try object(statePath)["deployments"] as? [[String: Any]] ?? [] }
        try parse()
    }

    mutating func parse() throws {
        func dict(_ text: String, _ path: String) throws -> [String: Any] {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
            else { throw Unreadable("\(path) is not a JSON object") }
            return o
        }
        config = try dict(configText, configPath)
        registry = try dict(registryText, registryPath)
        servers = try mcpText.map { try dict($0, mcpPath)["mcpServers"] as? [String: [String: Any]] ?? [:] } ?? [:]
        assets = []
        index = [:]
        let fm = FileManager.default
        func add(_ asset: Asset) {
            guard index[asset.id] == nil else { return }
            index[asset.id] = assets.count
            assets.append(asset)
        }
        for kind in LibraryKind.allCases where kind != .mcp {
            for e in entries(kind) {
                guard let id = e["id"] as? String, let source = e["source"] as? String,
                      !source.hasPrefix("/"), !source.split(separator: "/").contains("..") else { continue }
                add(Asset(id: LibraryID(kind: kind, name: id), source: source, path: assetsDir + "/" + source,
                          detail: "", tools: e["tools"] as? [String], displayName: e["display_name"] as? String))
            }
            let dir = assetsDir + "/" + kind.plural
            let listed = Set(assets.map(\.path))
            for name in (try? fm.contentsOfDirectory(atPath: dir))?.sorted() ?? []
            where plainName(name) && !name.contains(".backup-") && !listed.contains(dir + "/" + name) {
                var id = name
                var isDir: ObjCBool = false
                _ = fm.fileExists(atPath: dir + "/" + name, isDirectory: &isDir)
                if kind == .skill || kind == .hook {
                    guard isDir.boolValue else { continue }
                } else {
                    guard name.hasSuffix(".md") else { continue }
                    id = String(name.dropLast(name.hasSuffix(".agent.md") ? 9 : 3))
                }
                add(Asset(id: LibraryID(kind: kind, name: id), source: kind.plural + "/" + name, path: dir + "/" + name,
                          detail: ""))
            }
        }
        for name in servers.keys.sorted() {
            add(Asset(id: LibraryID(kind: .mcp, name: name), source: name, path: mcpPath,
                      detail: servers[name]?["description"] as? String ?? ""))
        }
    }

    func entries(_ kind: LibraryKind) -> [[String: Any]] { registry[kind.plural] as? [[String: Any]] ?? [] }
    func asset(_ id: LibraryID) -> Asset? { index[id].map { assets[$0] } }
    /// Active in the list (for some agent).
    func listed(_ id: LibraryID) -> Bool {
        id.kind == .mcp ? servers[id.name]?["enabled"] as? Bool ?? (servers[id.name] != nil)
            : entries(id.kind).contains { $0["id"] as? String == id.name }
    }

    private func settings(_ target: LibraryTarget) -> [String: Any]? {
        (config["targets"] as? [String: Any])?[target.rawValue] as? [String: Any]
    }
    /// Written to: on the list, or changed in its home only.
    func enabled(_ target: LibraryTarget) -> Bool { homeOnly[target] != nil || managed(target) }
    /// The list says so; osprey's own default is claude.
    func managed(_ target: LibraryTarget) -> Bool { settings(target)?["enabled"] as? Bool ?? (target == .claude) }
    func copies(_ target: LibraryTarget) -> Bool { settings(target)?["mode"] as? String == "copy" }
    func extraLinks(_ target: LibraryTarget) -> [(home: String, source: String)] {
        (settings(target)?["extraLinks"] as? [[String: String]] ?? []).compactMap {
            guard let h = $0["home"], let s = $0["source"],
                  [h, s].allSatisfy({ !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }) else { return nil }
            return (h, s)
        }
    }
    func allow(_ target: LibraryTarget, _ kind: LibraryKind) -> [String]? {
        kind.allowKey.flatMap { settings(target)?[$0] as? [String] }
    }

    func supports(_ kind: LibraryKind, _ spec: TargetSpec) -> Bool {
        guard enabled(spec.target) else { return false }
        switch kind {
        case .agent, .skill: return spec.selective.contains(kind)
        case .command: return spec.commandsDir != nil || spec.links.contains { $0.source == "commands" }
        case .hook: return spec.links.contains { $0.source == "hooks" }
        case .mcp: return spec.mcp != nil
        }
    }

    /// Whether the list says this agent gets the item.
    func wanted(_ id: LibraryID, _ spec: TargetSpec) -> Bool {
        if let only = homeOnly[spec.target] { return supports(id.kind, spec) && only.contains(id) }
        guard supports(id.kind, spec), listed(id) else { return false }
        if id.kind == .mcp {
            let exclude = (servers[id.name]?["targets"] as? [String: Any])?["exclude"] as? [String] ?? []
            return !exclude.contains(spec.target.rawValue)
        }
        return allow(spec.target, id.kind)?.contains(id.name) ?? true
    }

    func state(_ asset: Asset, _ spec: TargetSpec) -> LibraryState {
        guard supports(asset.id.kind, spec) else { return .unsupported }
        let want = wanted(asset.id, spec)
        let found: Found
        switch asset.id.kind {
        case .mcp: found = mcpFound(asset.id.name, spec)
        case .agent, .skill: found = inspect(placement(asset, spec))
        case .command, .hook:
            let folder = spec.commandsDir != nil && asset.id.kind == .command
                ? (spec.commandsDir!, "commands") : spec.links.first { $0.source == asset.id.kind.plural }!
            found = resolve(spec.home + "/" + folder.0) == resolve(assetsDir + "/" + folder.1) ? .ok : .absent
        }
        switch found {
        case .ok: return want ? .on : .extra
        case .absent: return want ? .missing : .off
        case .stale: return want ? .changed : .extra
        case .foreign: return want ? .changed : .off
        }
    }
}
