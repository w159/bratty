import Foundation

/// Reads one agent's user-level setup. Never writes.
public enum AgentScanner {
    public static func scan(_ agent: AgentID, roots: AgentRoots = AgentRoots()) -> AgentInventory {
        var s = Scan(agent: agent, roots: roots)
        switch agent {
        case .claude: s.claude()
        case .codex: s.codex()
        case .omp: s.omp()
        case .pi: s.pi()
        }
        s.out.items.sort { ($0.name, $0.path) < ($1.name, $1.path) }
        return s.out
    }

    static func realPath(_ path: String) -> String {
        guard let p = realpath(path, nil) else { return path }
        defer { free(p) }
        return String(cString: p)
    }

    /// Whether `path` resolves through a symlink below the home or config root, and whether its
    /// real location is inside a directory holding osprey.json.
    public static func location(of path: String, roots: AgentRoots) -> (symlink: Bool, osprey: Bool) {
        let real = realPath(path)
        // Compared below a resolved base, so a symlink above the home (/var) doesn't count.
        let bases = [roots.home, parent(roots.claudeDir), parent(roots.codexDir)]
        let base = bases.filter { path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
        let expected = base.map { realPath($0) + path.dropFirst($0.count) } ?? path
        var dir = real
        var osprey = false
        while dir.count > 1 {
            if FileManager.default.fileExists(atPath: dir + "/osprey.json") {
                osprey = true
                break
            }
            dir = parent(dir)
        }
        return (real != expected, osprey)
    }

    private static func parent(_ p: String) -> String { (p as NSString).deletingLastPathComponent }
}

private struct Scan {
    let agent: AgentID
    let roots: AgentRoots
    var out: AgentInventory
    private let fm = FileManager.default

    init(agent: AgentID, roots: AgentRoots) {
        self.agent = agent
        self.roots = roots
        out = AgentInventory(agent: agent)
    }

    // MARK: Agents

    mutating func claude() {
        let dir = roots.claudeDir
        for file in ["settings.json", "settings.local.json"] {
            let path = dir + "/" + file
            guard let o = json(path) else { continue }
            add(.settings, file, path, keys: o.keys.sorted())
            for (name, v) in o["enabledPlugins"] as? [String: Any] ?? [:] {
                add(.plugin, name, path, enabled: v as? Bool)
            }
            hooks(o, path)
        }
        if let o = json(roots.claudeJSON) { mcp(o, roots.claudeJSON) }
        definitions(dir + "/agents", ext: "md")
        skills(dir + "/skills")
    }

    mutating func codex() {
        let dir = roots.codexDir
        let config = dir + "/config.toml"
        if let entries = toml(config) {
            add(.settings, "config.toml", config, keys: unique(entries.compactMap(\.path.first)))
            func named(_ table: String) -> [(String, [MiniTOML.Entry])] {
                let under = entries.filter { $0.path.count > 1 && $0.path[0] == table }
                return Dictionary(grouping: under) { $0.path[1] }.map { ($0.key, $0.value) }
            }
            for (name, es) in named("mcp_servers") {
                let keys = es.filter { $0.path.count > 3 && ["env", "http_headers", "env_http_headers"].contains($0.path[2]) }
                    .map { $0.path[3] }
                add(.mcp, name, config, enabled: es.first { $0.path.count == 3 && $0.path[2] == "enabled" }?.flag ?? true,
                    keys: unique(keys))
            }
            for (name, es) in named("plugins") {
                add(.plugin, name, config, enabled: es.first { $0.path.count == 3 && $0.path[2] == "enabled" }?.flag)
            }
            // [hooks.state] holds trust hashes, not an event.
            for (name, _) in named("hooks") where name != "state" { add(.hook, name, config) }
        }
        let hooksFile = dir + "/hooks.json"
        if let o = json(hooksFile) { hooks(o, hooksFile) }
        definitions(dir + "/agents", ext: "toml")
        skills(dir + "/skills")
        skills(roots.home + "/.agents/skills")
    }

    mutating func omp() {
        let dir = roots.home + "/.omp/agent"
        let config = dir + "/config.yml"
        if let text = text(config) {
            do { add(.settings, "config.yml", config, keys: try MiniYAML.topKeys(text)) }
            catch { issue(config, error) }
        }
        let mcpFile = dir + "/mcp.json"
        if let o = json(mcpFile) { mcp(o, mcpFile) }
        let plugins = roots.home + "/.omp/plugins"
        let lock = plugins + "/omp-plugins.lock.json"
        let states = json(lock)?["plugins"] as? [String: Any] ?? [:]
        for (name, v) in states {
            add(.plugin, name, lock, enabled: (v as? [String: Any])?["enabled"] as? Bool ?? true)
        }
        let manifest = plugins + "/package.json"
        for name in (json(manifest)?["dependencies"] as? [String: Any] ?? [:]).keys where states[name] == nil {
            add(.plugin, name, manifest, enabled: true)
        }
        extensions(dir + "/extensions")
        definitions(dir + "/agents", ext: "md")
        skills(dir + "/skills")
        for stage in ["pre", "post"] {
            for file in list(dir + "/hooks/" + stage) where file.hasSuffix(".ts") {
                add(.hook, stage + "/" + String(file.dropLast(3)), dir + "/hooks/\(stage)/\(file)")
            }
        }
    }

    mutating func pi() {
        let dir = roots.home + "/.pi/agent"
        let settings = dir + "/settings.json"
        if let o = json(settings) {
            add(.settings, "settings.json", settings, keys: o.keys.sorted())
            // A package is a source string or {"source": ...}; a URL source may carry a token.
            for p in o["packages"] as? [Any] ?? [] {
                if let source = p as? String ?? (p as? [String: Any])?["source"] as? String {
                    add(.plugin, AgentSecrets.mask(source), settings)
                }
            }
        }
        let mcpFile = dir + "/mcp.json"
        if let o = json(mcpFile) { mcp(o, mcpFile) }
        extensions(dir + "/extensions")
        definitions(dir + "/agents", ext: "md")
        skills(dir + "/skills")
        skills(roots.home + "/.agents/skills")
    }

    // MARK: Shared shapes

    private mutating func mcp(_ o: [String: Any], _ path: String) {
        guard let raw = o["mcpServers"] else { return }
        guard let servers = raw as? [String: Any] else { return issue(path, Unreadable("mcpServers is not an object")) }
        let disabled = o["disabledServers"] as? [String] ?? []
        for (name, v) in servers {
            guard let def = v as? [String: Any] else {
                issue(path, Unreadable("an MCP server entry is not an object"))
                continue
            }
            let keys = ["env", "headers"].flatMap { (def[$0] as? [String: Any])?.keys.map { $0 } ?? [] }
            add(.mcp, name, path, enabled: disabled.contains(name) ? false : def["enabled"] as? Bool ?? true,
                keys: keys.sorted())
        }
    }

    private mutating func hooks(_ o: [String: Any], _ path: String) {
        guard let raw = o["hooks"] else { return }
        guard let events = raw as? [String: Any] else { return issue(path, Unreadable("hooks is not an object")) }
        for name in events.keys { add(.hook, name, path) }
    }

    private mutating func definitions(_ dir: String, ext: String, depth: Int = 0) {
        for file in list(dir) {
            let path = dir + "/" + file
            if isDirectory(path) {
                if depth < 3 { definitions(path, ext: ext, depth: depth + 1) }
            } else if (file as NSString).pathExtension == ext {
                add(.agent, (file as NSString).deletingPathExtension, path)
            }
        }
    }

    private mutating func skills(_ dir: String) {
        for name in list(dir) {
            let file = dir + "/\(name)/SKILL.md"
            if fm.fileExists(atPath: file) { add(.skill, name, file) }
        }
    }

    private mutating func extensions(_ dir: String) {
        for name in list(dir) where name.hasSuffix(".ts") || name.hasSuffix(".js") || isDirectory(dir + "/" + name) {
            add(.plugin, name, dir + "/" + name)
        }
    }

    // MARK: Files

    private mutating func add(_ kind: ItemKind, _ name: String, _ path: String, enabled: Bool? = nil, keys: [String] = []) {
        let at = AgentScanner.location(of: path, roots: roots)
        out.items.append(AgentItem(agent: agent, kind: kind, name: name, path: path, isSymlink: at.symlink,
                                   managedByOsprey: at.osprey, enabled: enabled, keys: keys))
    }

    private mutating func issue(_ path: String, _ error: Error) {
        let message = (error as? Unreadable)?.message ?? "cannot be read"
        out.issues.append(AgentIssue(path: path, message: message))
    }

    private func unique(_ a: [String]) -> [String] { Set(a).sorted() }

    private func isDirectory(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return fm.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    /// Visible entries; a missing directory is empty, an unlistable one is an issue.
    private mutating func list(_ dir: String) -> [String] {
        guard isDirectory(dir) else { return [] }
        do {
            // Through the real path: the listing call does not follow a symlinked directory.
            return try fm.contentsOfDirectory(atPath: AgentScanner.realPath(dir)).filter { !$0.hasPrefix(".") }.sorted()
        } catch {
            issue(dir, error)
            return []
        }
    }

    /// nil when the file does not exist; an issue when it exists and cannot be read.
    private mutating func text(_ path: String) -> String? {
        // attributesOfItem does not follow links, so a dangling symlink is still "there".
        guard (try? fm.attributesOfItem(atPath: path)) != nil else { return nil }
        let real = AgentScanner.realPath(path)
        let a = try? fm.attributesOfItem(atPath: real)
        // Regular files only (a FIFO would block the read).
        guard a?[.type] as? FileAttributeType == .typeRegular, (a?[.size] as? Int ?? .max) <= 20_000_000,
              let s = try? String(contentsOfFile: real, encoding: .utf8) else {
            issue(path, Unreadable("cannot be read"))
            return nil
        }
        return s
    }

    private mutating func json(_ path: String) -> [String: Any]? {
        guard let s = text(path) else { return nil }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] else {
            issue(path, Unreadable("not a JSON object"))
            return nil
        }
        return o
    }

    private mutating func toml(_ path: String) -> [MiniTOML.Entry]? {
        guard let s = text(path) else { return nil }
        do { return try MiniTOML.read(s) }
        catch {
            issue(path, error)
            return nil
        }
    }
}
