import Foundation
import BrattyHooks

// Changes to one agent's own setup, as `SyncPlan` steps that `SyncApplier` runs: preview, backup,
// atomic write and the changed-since check are the applier's. Nothing here writes.

public enum PluginAction: String, Sendable, CaseIterable {
    case install, uninstall, update
}

public enum MarketplaceAction: String, Sendable, CaseIterable {
    case add, remove, refresh
}

/// One handler of a claude or codex hooks file. `command` is masked.
public struct HookEntry: Sendable, Identifiable, Equatable {
    public let agent: AgentID
    public let event: String
    public let group: Int
    public let handler: Int
    public let matcher: String?
    public let command: String
    /// Bratty's own: installed and removed with its own buttons only.
    public let isBratty: Bool
    public let isCommand: Bool
    let raw: String
    let timeout: String?
    let otherFields: [String]
    public var id: String { "\(event)|\(group)|\(handler)" }
}

public enum ManagePlanner {
    static let managed = "managed by osprey, change it there"

    // MARK: Plugins

    /// The agent's own plugin CLI; for pi, its package commands.
    public static func plugin(_ action: PluginAction, _ name: String, agent: AgentID, roots: AgentRoots,
                              environment: [String: String]) -> SyncPlan {
        var plan = SyncPlan()
        if agent == .pi, AgentRunner.find("pi", environment) == nil {
            plan.gap(agent, "pi is not installed.")
            return plan
        }
        let file: String
        switch agent {
        case .claude: file = roots.claudeDir + "/settings.json"
        case .codex: file = roots.codexDir + "/config.toml"
        case .omp: file = roots.home + "/.omp/plugins/omp-plugins.lock.json"
        case .pi: file = roots.home + "/.pi/agent/settings.json"
        }
        if inOsprey(file) { plan.gap(agent, "plugins: \(managed)."); return plan }
        guard AgentSecrets.mask(name) == name else {
            plan.gap(agent, "that name holds a secret; install it in a terminal.")
            return plan
        }
        if agent == .codex, action == .update {
            var refresh = marketplace(.refresh, "", agent: agent, roots: roots)
            refresh.gap(agent, "has no plugin update; refreshing its marketplaces is the way to get new versions.")
            return refresh
        }
        let act: AgentAction
        switch action {
        case .install: act = .installPlugin(name: name)
        case .uninstall: act = .uninstallPlugin(name: name)
        case .update: act = .updatePlugin(name: name)
        }
        do {
            plan.add(agent, .command(try AgentCommand.argv(act, agent: agent)))
            if action != .uninstall {
                plan.gap(agent, agent == .pi
                         ? "a pi package runs code: its extensions execute and its skills can tell the model to run programs. Review the source first."
                         : "a plugin can run its own code in the agent.")
            }
            if agent == .pi, action == .update { plan.gap(agent, "this updates all installed packages.") }
        } catch {
            plan.gap(agent, (error as? AgentCommandError)?.message ?? "not possible")
        }
        return plan
    }

    // MARK: Marketplaces

    /// nil for pi, which has no marketplaces.
    public static func marketplaceList(_ agent: AgentID) -> [String]? {
        agent == .pi ? nil : [agent.rawValue, "plugin", "marketplace", "list"]
    }

    /// `value`: the source for add, the name for remove; refresh takes none.
    public static func marketplace(_ action: MarketplaceAction, _ value: String, agent: AgentID, roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        guard agent != .pi else {
            plan.gap(agent, "Bratty has no marketplace commands for it.")
            return plan
        }
        let file = settingsFile(agent, roots)
        if inOsprey(file) { plan.gap(agent, "marketplaces: \(managed)."); return plan }
        let base = [agent.rawValue, "plugin", "marketplace"]
        if action == .refresh {
            plan.add(agent, .command(base + [agent == .codex ? "upgrade" : "update"]))
            return plan
        }
        let value = value.trimmingCharacters(in: .whitespaces)
        if value.wholeMatch(of: /[A-Za-z0-9_@\/][A-Za-z0-9_.@\/:#~+=\-]*/) == nil {
            plan.gap(agent, "use a marketplace name, owner/repo, a URL or a full path.")
        } else if AgentSecrets.mask(value) != value {
            plan.gap(agent, "that value holds a secret; do it in a terminal.")
        } else {
            plan.add(agent, .command(base + [action.rawValue, value]))
            if action == .add { plan.gap(agent, "a marketplace lists plugins that run code; add only one you trust.") }
        }
        return plan
    }

    /// Where omp and pi keep extensions, their nearest thing to hooks.
    public static func extensionDir(_ agent: AgentID, _ roots: AgentRoots) -> String? {
        agent == .omp || agent == .pi ? roots.home + "/.\(agent.rawValue)/agent/extensions" : nil
    }

    // MARK: MCP

    /// The server's command line or URL, to prefill an edit; "" when it may hold a secret.
    public static func mcpTarget(_ name: String, agent: AgentID, roots: AgentRoots) -> String {
        guard let d = (try? SyncPlanner.read(agent, roots))?[name] else { return "" }
        let text = d.url ?? d.command.map(shellWord).joined(separator: " ")
        return safeDefinition(d) ? text : ""
    }

    private static func shellWord(_ w: String) -> String {
        if !w.isEmpty, w.allSatisfy({ $0.isLetter || $0.isNumber || "_./:@=-+,".contains($0) }) { return w }
        return "'" + w.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func safeDefinition(_ d: MCPDefinition) -> Bool {
        var plan = SyncPlan()
        return SyncPlanner.vetted("x", d, &plan) != nil
    }

    private static func definition(_ name: String, _ target: String, _ agent: AgentID,
                                   _ plan: inout SyncPlan) -> MCPDefinition? {
        let target = target.trimmingCharacters(in: .whitespaces)
        var d = MCPDefinition()
        if target.hasPrefix("http://") || target.hasPrefix("https://") {
            d.url = target
        } else {
            do { d.command = try AgentCommand.words(target) }
            catch {
                plan.gap(agent, (error as? AgentCommandError)?.message ?? "not a command line")
                return nil
            }
        }
        return SyncPlanner.vetted(name, d, &plan)
    }

    /// The JSON mcp.json of omp or pi, as text and parsed definitions; nil with the reason in the plan.
    private static func mcpJSON(_ agent: AgentID, _ roots: AgentRoots, _ plan: inout SyncPlan)
        -> (path: String, old: String?, present: [String: MCPDefinition])? {
        let path = SyncPlanner.mcpPath(agent, roots)
        if inOsprey(path) { plan.gap(agent, "MCP servers: \(managed)."); return nil }
        do { return (path, try fileText(path), try SyncPlanner.read(agent, roots)) }
        catch {
            plan.gap(agent, "\(path) cannot be read (\(reason(error))); it is not changed.")
            return nil
        }
    }

    public static func addMCP(_ name: String, target: String, agent: AgentID, roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        guard let d = definition(name, target, agent, &plan) else { return plan }
        if agent == .claude || agent == .codex {
            let path = SyncPlanner.mcpPath(agent, roots)
            if inOsprey(path) { plan.gap(agent, "MCP servers: \(managed)."); return plan }
            do {
                if try SyncPlanner.read(agent, roots)[name] != nil {
                    plan.gap(agent, "already has MCP server \(name).")
                    return plan
                }
                plan.add(agent, .command(try SyncPlanner.argv(name, d, agent)))
                SyncPlanner.startsItself(name, agent, &plan)
            } catch {
                plan.gap(agent, (error as? AgentCommandError)?.message ?? "\(path) cannot be read (\(reason(error))).")
            }
            return plan
        }
        guard let file = mcpJSON(agent, roots, &plan) else { return plan }
        if file.present[name] != nil { plan.gap(agent, "already has MCP server \(name)."); return plan }
        do {
            let (new, added) = try JSONInsert.servers([(name, d)], into: file.old)
            edit(&plan, agent, roots, file.path, file.old, new, added, verb: file.old == nil ? "create " : "add to ")
            SyncPlanner.startsItself(name, agent, &plan)
        } catch {
            plan.gap(agent, "\(file.path) is not changed: \(reason(error))")
        }
        return plan
    }

    public static func removeMCP(_ name: String, agent: AgentID, roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        guard agent == .omp || agent == .pi else {
            let path = SyncPlanner.mcpPath(agent, roots)
            if inOsprey(path) { plan.gap(agent, "MCP servers: \(managed)."); return plan }
            guard let check = SyncPlanner.unchanged(name, agent, roots) else {
                plan.gap(agent, "has no MCP server \(name).")
                return plan
            }
            do {
                plan.add(agent, .command(try AgentCommand.argv(.removeMCP(name: name), agent: agent)))
                plan.steps[plan.steps.count - 1].unchanged = check
            } catch {
                plan.gap(agent, (error as? AgentCommandError)?.message ?? "not possible")
            }
            return plan
        }
        guard let file = mcpJSON(agent, roots, &plan) else { return plan }
        guard let old = file.old, file.present[name] != nil else {
            plan.gap(agent, "has no MCP server \(name).")
            return plan
        }
        do {
            var doc = try JSONSplice(old)
            try doc.remove(["mcpServers"], name)
            edit(&plan, agent, roots, file.path, old, try doc.checked(), "MCP server \(name)", verb: "remove from ")
        } catch {
            plan.gap(agent, "\(file.path) is not changed: \(reason(error))")
        }
        return plan
    }

    /// env, headers and bearer settings were meant for the old command or URL: an in-place change
    /// would send them to the new one.
    static func refuseKept(_ name: String, _ have: MCPDefinition, _ agent: AgentID, _ path: String,
                           _ plan: inout SyncPlan) -> Bool {
        let kept = (have.envNames.isEmpty ? [] : ["env"]) + (have.headerNames.isEmpty ? [] : ["headers"])
            + (have.bearerEnv != nil ? ["bearer token setting"] : [])
            + have.extras.filter { $0.firstMatch(of: /(?i)bearer|auth|token|header|env|cred|secret|key|cookie/) != nil }
        guard !kept.isEmpty else { return false }
        plan.gap(agent, "\(name) has \(kept.joined(separator: ", ")) that would go to the new command or URL; change it in the file.")
        plan.add(agent, .openFile(path: path))
        return true
    }

    /// omp and pi: the command or URL is replaced in place, every other field stays, and a server
    /// with credentials is refused. claude and codex can only remove and add again, so a server with anything more than that is refused.
    public static func editMCP(_ name: String, target: String, agent: AgentID, roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        guard var d = definition(name, target, agent, &plan) else { return plan }
        let path = SyncPlanner.mcpPath(agent, roots)
        if inOsprey(path) { plan.gap(agent, "MCP servers: \(managed)."); return plan }
        let have: MCPDefinition
        do {
            guard let found = try SyncPlanner.read(agent, roots)[name] else {
                plan.gap(agent, "has no MCP server \(name).")
                return plan
            }
            have = found
        } catch {
            plan.gap(agent, "\(path) cannot be read (\(reason(error))); it is not changed.")
            return plan
        }
        d.sse = d.url != nil && have.sse
        if d.command == have.command && d.url == have.url {
            plan.gap(agent, "nothing to change.")
            return plan
        }
        if agent == .omp || agent == .pi {
            if refuseKept(name, have, agent, path, &plan) { return plan }
            do {
                let old = try fileText(path) ?? ""
                var doc = try JSONSplice(old)
                try replaceServer(name, d, was: have, in: &doc)
                let shown = "\(name): \(d.url ?? AgentCommand.display(d.command))"
                edit(&plan, agent, roots, path, old, try doc.checked(), shown, verb: "change in ")
            } catch {
                plan.gap(agent, "\(path) is not changed: \(reason(error))")
            }
            return plan
        }
        replaceByCLI(name, d, was: have, agent: agent, path: path, &plan)
        return plan
    }

    /// Changes command or URL of an mcp.json entry; every other field stays.
    static func replaceServer(_ name: String, _ d: MCPDefinition, was have: MCPDefinition, in doc: inout JSONSplice) throws {
        let at = ["mcpServers", name]
        if let url = d.url {
            try doc.remove(at, "command")
            try doc.remove(at, "args")
            try doc.set(at, "type", .string(d.sse ? "sse" : "http"))
            try doc.set(at, "url", .string(url))
        } else {
            try doc.remove(at, "url")
            if have.url != nil { try doc.remove(at, "type") }
            try doc.set(at, "command", .string(d.command[0]))
            if d.command.count > 1 { try doc.set(at, "args", .array(d.command.dropFirst().map { .string($0) })) }
            else { try doc.remove(at, "args") }
        }
    }

    /// claude and codex: remove and add again, refused when something would be lost.
    static func replaceByCLI(_ name: String, _ d: MCPDefinition, was have: MCPDefinition, agent: AgentID,
                             path: String, _ plan: inout SyncPlan) {
        let lost = (have.envNames.isEmpty ? [] : ["env"]) + (have.headerNames.isEmpty ? [] : ["headers"])
            + have.extras + (have.disabled ? ["disabled state"] : []) + (have.bearerEnv != nil ? ["bearer token setting"] : [])
        if !lost.isEmpty {
            plan.gap(agent, "editing \(name) with the CLI would lose \(lost.joined(separator: ", ")); change it in the file.")
            plan.add(agent, .openFile(path: path))
            return
        }
        // A failed add is undone with the original argv, which must be safe to run and to show.
        var unused = SyncPlan()
        guard SyncPlanner.vetted(name, have, &unused) != nil else {
            plan.gap(agent, "\(name) could not be put back if the edit failed (its command or URL may hold a secret); change it in the file.")
            plan.add(agent, .openFile(path: path))
            return
        }
        do {
            let restore = try SyncPlanner.argv(name, have, agent)
            let remove = try AgentCommand.argv(.removeMCP(name: name), agent: agent)
            let add = try SyncPlanner.argv(name, d, agent)
            guard let text = try fileText(path),
                  let print = SyncPlanner.fingerprint(name, text, codex: agent == .codex) else {
                plan.gap(agent, "has no MCP server \(name).")
                return
            }
            plan.add(agent, .command(remove))
            plan.steps[plan.steps.count - 1].unchanged = .init(name: name, file: path, codex: agent == .codex, fingerprint: print)
            plan.add(agent, .command(add), note: "If this step fails, \(name) is added again as it was.")
            plan.steps[plan.steps.count - 1].restore = .init(name: name, argv: restore)
        } catch {
            plan.gap(agent, (error as? AgentCommandError)?.message ?? "not possible")
        }
    }

    // MARK: Settings

    public static func settingsFile(_ agent: AgentID, _ roots: AgentRoots) -> String {
        switch agent {
        case .claude: return roots.claudeDir + "/settings.json"
        case .codex: return roots.codexDir + "/config.toml"
        case .omp: return roots.home + "/.omp/agent/config.yml"
        case .pi: return roots.home + "/.pi/agent/settings.json"
        }
    }

    public static func looksSecret(_ key: String, _ value: String?) -> Bool {
        if key.firstMatch(of: /(?i)token|secret|passw|api[_\-]?key|apikey|credential|auth|cookie|private|key$/) != nil {
            return true
        }
        let pair = "\(key)=\(value ?? "")"
        return AgentSecrets.mask(pair) != pair
    }

    /// Keys that widen what an agent may do, or make it run or send to something new.
    public static func loosensSafety(_ key: String) -> Bool {
        key.firstMatch(of: /(?i)permission|sandbox|approv|bypass|danger|yolo|trust|allow|deny|disable|skip|profile|hook|notify|helper|command|shell|env|mcp|plugin|marketplace|network|base_?url|endpoint|proxy/) != nil
    }

    /// nil value: remove the key.
    public static func setting(_ key: String, value: String?, agent: AgentID, roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        let file = settingsFile(agent, roots)
        if inOsprey(file) { plan.gap(agent, "settings: \(managed)."); return plan }
        guard key.wholeMatch(of: /[A-Za-z0-9_$][A-Za-z0-9_.\-]*/) != nil else {
            plan.gap(agent, "that is not a settings key.")
            return plan
        }
        if looksSecret(key, value) {
            plan.gap(agent, "that looks like a secret; set it yourself.")
            plan.add(agent, .openFile(path: file))
            return plan
        }
        if loosensSafety(key) {
            plan.gap(agent, "\(key) controls what the agent may do or run; change it yourself.")
            plan.add(agent, .openFile(path: file))
            return plan
        }
        if agent == .omp {
            guard let value else { plan.add(agent, .command(["omp", "config", "reset", key])); return plan }
            if value.hasPrefix("-") { plan.gap(agent, "a value may not start with -.") }
            else { plan.add(agent, .command(["omp", "config", "set", key, value])) }
            return plan
        }
        guard !key.contains("."), !key.contains("$") else {
            plan.gap(agent, "only a top-level key can be changed here.")
            return plan
        }
        do {
            let old = try fileText(file)
            guard old != nil || value != nil else { plan.gap(agent, "\(file) has no \(key)."); return plan }
            let result = agent == .codex ? try toml(old ?? "", key, value) : try json(old ?? "{}\n", key, value)
            guard let (new, was, now) = result else {
                plan.gap(agent, value == nil ? "\(file) has no \(key)." : "\(key) already has that value.")
                return plan
            }
            if let was, looksSecret(key, was) {
                plan.gap(agent, "\(key) holds what looks like a secret; change it yourself.")
                plan.add(agent, .openFile(path: file))
                return plan
            }
            let shown = now.map { "\(key): \(was ?? "not set") -> \($0)" } ?? "\(key) (was \(was ?? ""))"
            edit(&plan, agent, roots, file, old, new, shown,
                 verb: old == nil ? "create " : value == nil ? "remove from " : "set in ")
        } catch {
            plan.gap(agent, "\(file) is not changed: \(reason(error))")
        }
        return plan
    }

    /// true/false and numbers as typed, unless the file holds a string; `"x"` forces a string.
    private static func literal(_ value: String, wasString: Bool) -> String {
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { return JSONSplice.quote(String(value.dropFirst().dropLast())) }
        if !wasString, value.wholeMatch(of: /true|false|-?(0|[1-9][0-9]*)(\.[0-9]+)?/) != nil { return value }
        return JSONSplice.quote(value)
    }

    private typealias Change = (new: String, was: String?, now: String?)

    private static func json(_ text: String, _ key: String, _ value: String?) throws -> Change? {
        var doc = try JSONSplice(text)
        let was = try doc.raw([], key)
        if let was, was.hasPrefix("{") || was.hasPrefix("[") || was == "null" {
            throw Unreadable("\(key) is not a text, number or true/false value")
        }
        guard let value else {
            guard was != nil else { return nil }
            try doc.remove([], key)
            return (try doc.checked(), was, nil)
        }
        let now = literal(value, wasString: was?.hasPrefix("\"") == true)
        guard now != was else { return nil }
        try doc.set([], key, .raw(now))
        return (try doc.checked(), was, now)
    }

    private static func toml(_ text: String, _ key: String, _ value: String?) throws -> Change? {
        let entries = try MiniTOML.read(text)
        let found = entries.filter { $0.path.first == key }
        var scalars = Array(text.unicodeScalars)
        func string(_ r: Range<Int>) -> String {
            var s = String.UnicodeScalarView()
            s.append(contentsOf: scalars[r])
            return String(s)
        }
        var was: String?
        var spot: (key: Int, value: Range<Int>)?
        if !found.isEmpty {
            guard found.count == 1, found[0].path.count == 1, let at = found[0].at else {
                throw Unreadable("\(key) is a table or appears twice")
            }
            was = string(at.value)
            if was?.hasPrefix("[") == true || was?.hasPrefix("{") == true || was?.wholeMatch(of: /[0-9]{4}-.*|[0-9]{2}:.*/) != nil {
                throw Unreadable("\(key) is not a text, number or true/false value")
            }
            spot = at
        }
        let newline = text.utf8.contains(13) ? "\r\n" : "\n"
        var now: String?
        if let value {
            now = literal(value, wasString: was?.hasPrefix("\"") == true || was?.hasPrefix("'") == true)
            if now == was { return nil }
            if let spot {
                scalars.replaceSubrange(spot.value, with: now!.unicodeScalars)
            } else {
                // After the last top-level assignment, so no table takes the key.
                var at = entries.compactMap { $0.at?.value.upperBound }.max() ?? 0
                if at > 0 {
                    while at < scalars.count, scalars[at] != "\n" { at += 1 }
                    let ends = at < scalars.count
                    if ends { at += 1 }
                    scalars.insert(contentsOf: ((ends ? "" : newline) + "\(key) = \(now!)" + newline).unicodeScalars, at: at)
                } else {
                    scalars.insert(contentsOf: ("\(key) = \(now!)" + newline).unicodeScalars, at: 0)
                }
            }
        } else {
            guard let spot else { return nil }
            var from = spot.key, to = spot.value.upperBound
            while from > 0, scalars[from - 1] != "\n" { from -= 1 }
            while to < scalars.count, scalars[to] != "\n" { to += 1 }
            if to < scalars.count { to += 1 }
            scalars.removeSubrange(from..<to)
        }
        let new = string(0..<scalars.count)
        _ = try MiniTOML.read(new)
        return (new, was, now)
    }

    // MARK: Custom agents

    public struct Definition: Equatable, Sendable {
        public var name: String
        public var description: String
        public var prompt: String
        /// Fields of the source a copy does not carry.
        public var dropped: [String] = []
    }

    static func agentDir(_ agent: AgentID, _ roots: AgentRoots) -> String {
        switch agent {
        case .claude: return roots.claudeDir + "/agents"
        case .codex: return roots.codexDir + "/agents"
        case .omp: return roots.home + "/.omp/agent/agents"
        case .pi: return roots.home + "/.pi/agent/agents"
        }
    }

    static func render(_ d: Definition, _ agent: AgentID) -> String {
        let q = JSONSplice.quote
        let prompt = d.prompt.hasSuffix("\n") ? d.prompt : d.prompt + "\n"
        if agent == .codex {
            let plain = !prompt.contains("'''") && !prompt.unicodeScalars.contains { $0.value < 32 && $0 != "\n" && $0 != "\t" }
            return "name = \(q(d.name))\ndescription = \(q(d.description))\ndeveloper_instructions = "
                + (plain ? "'''\n\(prompt)'''" : q(prompt)) + "\n"
        }
        return "---\nname: \(q(d.name))\ndescription: \(q(d.description))\n---\n\n\(prompt)"
    }

    static func parse(_ text: String, _ agent: AgentID, fileName: String) throws -> Definition {
        var d = Definition(name: fileName, description: "", prompt: "")
        if agent == .codex {
            let wanted: Set = ["name", "description", "developer_instructions"]
            var dropped: Set<String> = []
            for e in try MiniTOML.read(text, keep: { $0.count == 1 && wanted.contains($0[0]) }) {
                switch e.path.count == 1 ? e.path[0] : "" {
                case "name": d.name = e.strings?.first ?? d.name
                case "description": d.description = e.strings?.first ?? ""
                case "developer_instructions": d.prompt = e.strings?.first ?? ""
                default: dropped.insert(e.path[0])
                }
            }
            d.dropped = dropped.sorted()
        } else {
            var lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init)
            if lines.first == "---" {
                guard let end = lines.dropFirst().firstIndex(of: "---") else { throw Unreadable("its frontmatter does not end") }
                var key = ""
                var fields: [String: [String]] = [:]
                for line in lines[1..<end] {
                    if let m = line.wholeMatch(of: /([A-Za-z0-9_\-]+):(.*)/) {
                        key = String(m.1)
                        fields[key] = [String(m.2).trimmingCharacters(in: .whitespaces)]
                    } else if !key.isEmpty {
                        fields[key]?.append(line.trimmingCharacters(in: .whitespaces))
                    }
                }
                func value(_ parts: [String]) throws -> String {
                    var parts = parts
                    let first = parts.first ?? ""
                    if first.hasPrefix("|") || first.hasPrefix(">") {
                        return parts.dropFirst().joined(separator: first.hasPrefix("|") ? "\n" : " ")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    parts.removeAll(where: \.isEmpty)
                    let s = parts.joined(separator: " ")
                    if s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") {
                        guard let out = (try? JSONSerialization.jsonObject(with: Data(s.utf8), options: .fragmentsAllowed)) as? String
                        else { throw Unreadable("a quoted value in its frontmatter is not understood") }
                        return out
                    }
                    if s.count >= 2, s.hasPrefix("'"), s.hasSuffix("'") {
                        return s.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
                    }
                    return s
                }
                if let n = fields["name"] { d.name = try value(n) }
                if let n = fields["description"] { d.description = try value(n) }
                d.dropped = fields.keys.filter { $0 != "name" && $0 != "description" }.sorted()
                lines.removeFirst(end + 1)
            }
            d.prompt = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
        }
        guard !d.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Unreadable("it has no prompt") }
        return d
    }

    /// `replacing`: the target's copy of this name, moved to the Trash before the new one is written.
    private static func create(_ d: Definition, file: String, _ agent: AgentID, _ roots: AgentRoots,
                               replacing: String? = nil, _ plan: inout SyncPlan) {
        guard file.wholeMatch(of: /[A-Za-z0-9_][A-Za-z0-9_.\-]*/) != nil else {
            return plan.gap(agent, "an agent's name may hold letters, digits and _ . - only.")
        }
        if d.name.contains(where: \.isNewline) {
            return plan.gap(agent, "agent \(file): its name holds a line break.")
        }
        let path = agentDir(agent, roots) + "/" + file + (agent == .codex ? ".toml" : ".md")
        if inOsprey(path) { return plan.gap(agent, "agent \(file): \(managed).") }
        let text = render(d, agent)
        guard AgentSecrets.mask(text) == text else {
            return plan.gap(agent, "agent \(file) looks like it holds a secret; write the file yourself.")
        }
        if let replacing {
            if inOsprey(replacing) { return plan.gap(agent, "agent \(file): \(managed).") }
            if replacing != path, exists(path) { return plan.gap(agent, "has another file at \(path); it is not overwritten.") }
            plan.add(agent, .trash(path: replacing))
        } else if exists(path) {
            let same = (try? fileText(path)) == text
            return plan.gap(agent, same ? "already has agent \(file)." : "has a different agent at \(path); it is not overwritten.")
        }
        edit(&plan, agent, roots, path, nil, text, text, verb: "create ")
        if replacing != nil {
            // The old entry (perhaps a link) is gone when this runs.
            place(&plan, entryPath(path), agent, roots)
        }
    }

    public static func newAgent(_ name: String, description: String, prompt: String, agent: AgentID,
                                roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        let description = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if description.isEmpty || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            plan.gap(agent, "an agent needs a description and a prompt.")
            return plan
        }
        create(Definition(name: name, description: description, prompt: prompt), file: name, agent, roots, &plan)
        return plan
    }

    public static func copyAgent(_ path: String, from: AgentID, to: AgentID, roots: AgentRoots,
                                 replace: Bool = false) -> SyncPlan {
        var plan = SyncPlan()
        let file = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        do {
            guard let text = try fileText(path) else { throw Unreadable("it is gone") }
            let d = try parse(text, from, fileName: file)
            let have = AgentScanner.scan(to, roots: roots).items(.agent).first { $0.name == file }
            var replaced: Definition?
            if let have {
                let old = ((try? fileText(have.path)) ?? nil).flatMap { try? parse($0, to, fileName: file) }
                if old.map({ $0.name == d.name && $0.description == d.description && $0.prompt == d.prompt }) == true {
                    plan.gap(to, "already has agent \(file).")
                    return plan
                }
                if !replace {
                    plan.gap(to, "has a different agent at \(have.path); it is not overwritten.")
                    return plan
                }
                replaced = old
            }
            create(d, file: file, to, roots, replacing: have?.path, &plan)
            if have != nil, !plan.steps.isEmpty { losses(of: replaced, file, to, &plan) }
            if !plan.steps.isEmpty, !d.dropped.isEmpty {
                plan.gap(to, "not carried over from \(file): \(d.dropped.joined(separator: ", ")).")
            }
        } catch {
            plan.gap(nil, "Agent \(file) is not copied: \(reason(error))")
        }
        return plan
    }

    /// What the target's own file had and the copy that replaces it has not, restrictions first.
    private static func losses(of old: Definition?, _ file: String, _ agent: AgentID, _ plan: inout SyncPlan) {
        let limits: Set = ["tools", "disallowedTools", "allowed-tools", "permissionMode", "permission_mode",
                           "permissions", "sandbox_mode", "approval_policy"]
        var lines: [String] = []
        if let old {
            let first = old.dropped.filter(limits.contains)
            let lost = first + old.dropped.filter { !limits.contains($0) }
            if !lost.isEmpty { lines.append("the replaced \(file) had \(lost.joined(separator: ", ")); the copy does not.") }
            if !first.isEmpty { lines.append("the replaced agent limited its tools; the copy does not") }
        } else {
            lines.append("the replaced \(file) could not be read; whatever limited it is not in the copy.")
        }
        // Said before anything else.
        plan.gaps.insert(contentsOf: lines.map { "\(agent.rawValue): \($0)" }, at: 0)
    }

    public static func removeAgent(_ path: String, agent: AgentID, roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        if inOsprey(path) { plan.gap(agent, "agent: \(managed).") }
        else if !path.hasPrefix(agentDir(agent, roots) + "/") || !exists(path) { plan.gap(agent, "\(path) was not found.") }
        else { plan.add(agent, .trash(path: path)) }
        return plan
    }

    // MARK: Skills

    /// Adds the folder as a skill; a differing copy of the same name goes to the Trash first.
    public static func addSkill(from folder: String, agent: AgentID, roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        let from = URL(fileURLWithPath: folder).path
        let name = (from as NSString).lastPathComponent
        guard plainName(name), exists(from + "/SKILL.md") else {
            plan.gap(nil, "\(from) is not a skill folder: it has no SKILL.md.")
            return plan
        }
        do { try SkillFolder.check(from) }
        catch {
            plan.gap(nil, "Skill \(name) is not copied: \(reason(error))")
            return plan
        }
        let existing = SyncPlanner.sourceSkillDirs(agent, roots).map { $0 + "/" + name }.first(where: exists)
        let to = existing ?? SyncPlanner.targetSkillDir(agent, roots) + "/" + name
        if inOsprey(to) || inOsprey(to + "/SKILL.md") { plan.gap(agent, "skill \(name): \(managed)."); return plan }
        if resolve(from) == resolve(to) || resolve(from).hasPrefix(resolve(to) + "/") {
            plan.gap(agent, "that folder is the installed skill itself.")
            return plan
        }
        if existing != nil {
            if SkillFolder.same(from, to) { plan.gap(agent, "already has skill \(name)."); return plan }
            plan.add(agent, .trash(path: to), note: SyncPlanner.sharedWith(to, name, agent, roots))
        }
        plan.add(agent, .copy(from: from, to: to))
        place(&plan, entryPath(to), agent, roots)
        plan.gap(agent, "a skill can hold scripts the agent runs; add only what you trust.")
        return plan
    }

    // MARK: Hooks

    public static func hooksFile(_ agent: AgentID, _ roots: AgentRoots) -> String? {
        switch agent {
        case .claude: return roots.claudeDir + "/settings.json"
        case .codex: return roots.codexDir + "/hooks.json"
        case .omp, .pi: return nil
        }
    }

    public static func hookEvents(_ agent: AgentID) -> [String] {
        switch agent {
        case .claude: return HookInstaller.events
        case .codex: return CodexHookInstaller.events
        case .omp, .pi: return []
        }
    }

    /// Why a hook cannot be added to this agent; nil when it can.
    public static func noHooks(_ agent: AgentID) -> String? {
        switch agent {
        case .claude, .codex: return nil
        case .omp: return "omp hooks are TypeScript files; Bratty cannot add, remove or copy command hooks there."
        case .pi: return "pi has no command hooks; its extensions are TypeScript files Bratty does not write."
        }
    }

    public static func hooks(_ agent: AgentID, roots: AgentRoots) -> [HookEntry] {
        guard let file = hooksFile(agent, roots), let text = (try? fileText(file)) ?? nil,
              let root = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let events = root["hooks"] as? [String: Any] else { return [] }
        var out: [HookEntry] = []
        for event in events.keys.sorted() {
            for (g, group) in (events[event] as? [Any] ?? []).enumerated() {
                guard let group = group as? [String: Any] else { continue }
                for (h, handler) in (group["hooks"] as? [Any] ?? []).enumerated() {
                    let def = handler as? [String: Any] ?? [:]
                    let raw = def["command"] as? String ?? ""
                    out.append(HookEntry(
                        agent: agent, event: event, group: g, handler: h, matcher: group["matcher"] as? String,
                        command: SyncPlanner.hookHoldsSecret(raw) ? "(hidden: may hold a secret)" : AgentSecrets.mask(raw),
                        isBratty: HookInstaller.isOurs(command: raw),
                        isCommand: def["type"] as? String == "command" && !raw.isEmpty, raw: raw,
                        timeout: (def["timeout"] as? NSNumber).map { "\($0)" },
                        otherFields: def.keys.filter { !["type", "command", "timeout"].contains($0) }.sorted()))
                }
            }
        }
        return out
    }

    private struct NewHook {
        var event: String
        var matcher: String?
        var command: String
        var timeout: String?

        var group: JSONSplice.Value {
            var handler: [(String, JSONSplice.Value)] = [("type", .string("command")), ("command", .string(command))]
            if let timeout { handler.append(("timeout", .raw(timeout))) }
            var out: [(String, JSONSplice.Value)] = []
            if let matcher, !matcher.isEmpty { out.append(("matcher", .string(matcher))) }
            out.append(("hooks", .array([.object(handler)])))
            return .object(out)
        }
    }

    private static func append(_ new: [NewHook], to agent: AgentID, roots: AgentRoots, _ plan: inout SyncPlan) {
        guard let file = hooksFile(agent, roots), !new.isEmpty else { return }
        if inOsprey(file) { return plan.gap(agent, "hooks: \(managed).") }
        do {
            let old = try fileText(file)
            var doc = try JSONSplice(old ?? "{}\n")
            var shown: [String] = []
            for hook in new {
                if try doc.raw([], "hooks") == nil { try doc.set([], "hooks", .object([])) }
                if try doc.raw(["hooks"], hook.event) == nil { try doc.set(["hooks"], hook.event, .array([])) }
                try doc.append(["hooks"], hook.event, hook.group)
                shown.append("\(hook.event)" + (hook.matcher.map { " [\($0)]" } ?? "") + " runs: \(hook.command)")
            }
            edit(&plan, agent, roots, file, old, try doc.checked(), shown.joined(separator: "\n"),
                 verb: old == nil ? "create " : "add to ")
            plan.steps[plan.steps.count - 1].note = "A hook runs that command by itself, without asking, each time the event fires."
            if agent == .codex { plan.gap(agent, "codex asks you to trust a new hook before it runs it.") }
        } catch {
            plan.gap(agent, "\(file) is not changed: \(reason(error))")
        }
    }

    public static func addHook(event: String, matcher: String, command: String, agent: AgentID, roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        if let why = noHooks(agent) { plan.gap(agent, why); return plan }
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let matcher = matcher.trimmingCharacters(in: .whitespaces)
        if !hookEvents(agent).contains(event) { plan.gap(agent, "has no \(event) event.") }
        else if command.isEmpty { plan.gap(agent, "a hook needs a command.") }
        else if HookInstaller.isOurs(command: command) { plan.gap(agent, "Bratty's own hooks are installed with their own buttons.") }
        else if SyncPlanner.hookHoldsSecret(command) {
            plan.gap(agent, "that command looks like it holds a secret; have it read the value from a file or the keychain.")
        }
        else { append([NewHook(event: event, matcher: matcher.isEmpty ? nil : matcher, command: command)], to: agent, roots: roots, &plan) }
        return plan
    }

    public static func removeHook(_ entry: HookEntry, roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        let agent = entry.agent
        guard let file = hooksFile(agent, roots) else { plan.gap(agent, noHooks(agent) ?? ""); return plan }
        if inOsprey(file) { plan.gap(agent, "hooks: \(managed)."); return plan }
        if entry.isBratty { plan.gap(agent, "Bratty's own hooks are removed with their own button."); return plan }
        guard hooks(agent, roots: roots).contains(entry) else {
            plan.gap(agent, "that hook changed; refresh and try again.")
            return plan
        }
        do {
            let old = try fileText(file) ?? ""
            var doc = try JSONSplice(old)
            let path: [JSONSplice.Step] = [.key("hooks"), .key(entry.event), .index(entry.group), .key("hooks")]
            try doc.removeElement(path, entry.handler)
            // What the removal emptied goes with it.
            if try doc.count(path) == 0 {
                try doc.removeElement([.key("hooks"), .key(entry.event)], entry.group)
                if try doc.count([.key("hooks"), .key(entry.event)]) == 0 { try doc.remove(["hooks"], entry.event) }
            }
            edit(&plan, agent, roots, file, old, try doc.checked(), "\(entry.event) hook: \(entry.command)", verb: "remove from ")
            if agent == .codex { plan.gap(agent, "codex may ask you to trust the hooks after this one again.") }
        } catch {
            plan.gap(agent, "\(file) is not changed: \(reason(error))")
        }
        return plan
    }

    public static func copyHooks(_ entries: [HookEntry], to: AgentID, roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        if let why = noHooks(to) { plan.gap(to, why); return plan }
        if let why = entries.lazy.compactMap({ noHooks($0.agent) }).first { plan.gap(nil, why); return plan }
        let have = hooks(to, roots: roots)
        var new: [NewHook] = []
        for e in entries where e.agent != to {
            let what = "\(e.event) hook \(e.command)"
            if e.isBratty { plan.gap(to, "\(what): Bratty's own hooks have their own install button.") }
            else if !e.isCommand { plan.gap(to, "\(e.event): only command hooks can be copied.") }
            else if !hookEvents(to).contains(e.event) { plan.gap(to, "\(what): \(to.rawValue) has no \(e.event) event.") }
            else if e.command != e.raw { plan.gap(to, "\(what): it looks like it holds a secret; add it yourself.") }
            else if have.contains(where: { $0.event == e.event && $0.matcher == e.matcher && $0.raw == e.raw }) {
                plan.gap(to, "already has \(what).")
            } else {
                new.append(NewHook(event: e.event, matcher: e.matcher, command: e.raw, timeout: e.timeout))
                if !e.otherFields.isEmpty { plan.gap(to, "\(what): not carried over: \(e.otherFields.joined(separator: ", ")).") }
                if e.matcher?.isEmpty == false { plan.gap(to, "\(what): check that the matcher names \(to.rawValue)'s tools.") }
                if e.raw.contains("CLAUDE_") { plan.gap(to, "\(what): it uses CLAUDE_ variables, which codex may not set.") }
            }
        }
        append(new, to: to, roots: roots, &plan)
        return plan
    }

    // MARK: Shared

    private static func edit(_ plan: inout SyncPlan, _ agent: AgentID, _ roots: AgentRoots, _ path: String,
                             _ old: String?, _ new: String, _ shown: String, verb: String) {
        plan.add(agent, .edit(path: path, old: old, new: new, added: shown))
        plan.steps[plan.steps.count - 1].verb = verb
        place(&plan, resolve(path), agent, roots)
    }

    /// Records where the last step really writes, and whether that leaves the agent's folders.
    static func place(_ plan: inout SyncPlan, _ real: String, _ agent: AgentID, _ roots: AgentRoots) {
        let folders: [String]
        switch agent {
        case .claude: folders = [roots.claudeDir]
        case .codex: folders = [roots.codexDir, roots.home + "/.agents"]
        case .omp: folders = [roots.home + "/.omp"]
        case .pi: folders = [roots.home + "/.pi"]
        }
        let i = plan.steps.count - 1
        plan.steps[i].realPath = real
        plan.steps[i].outsideRoot = !folders.contains { real.hasPrefix(entryPath($0) + "/") }
    }
}

/// Edits a JSON document by splicing bytes: what is not changed stays byte-identical.
struct JSONSplice {
    enum Step { case key(String), index(Int) }

    indirect enum Value {
        case string(String)
        /// Already JSON text.
        case raw(String)
        case array([Value])
        case object([(String, Value)])
    }

    private var b: [UInt8]
    private let newline: String
    private var unit = "  "
    private var compact = false

    init(_ text: String) throws {
        b = Array(text.utf8)
        newline = b.contains(13) ? "\r\n" : "\n"
        guard (try? JSONSerialization.jsonObject(with: Data(b))) is [String: Any] else { throw Unreadable("not a JSON object") }
        let root = rootStart
        if let first = JSONInsert.members(b, root).first {
            if let nl = b[(root + 1)..<first.keyStart].lastIndex(of: 10) {
                unit = String(decoding: b[(nl + 1)..<first.keyStart], as: UTF8.self)
            } else {
                compact = true
            }
        }
    }

    static func quote(_ s: String) -> String { JSONInsert.quote(s) }

    func checked() throws -> String {
        guard (try? JSONSerialization.jsonObject(with: Data(b))) is [String: Any] else { throw Unreadable("the edit failed") }
        return String(decoding: b, as: UTF8.self)
    }

    private var rootStart: Int {
        var i = b.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        JSONInsert.skipSpace(b, &i)
        return i
    }

    /// One past the value starting at `start`.
    private func end(_ start: Int) -> Int {
        var i = start, depth = 0
        while i < b.count {
            let c = b[i]
            if c == UInt8(ascii: "\"") {
                i = JSONInsert.stringEnd(b, i)
                if depth == 0 { return i }
                continue
            }
            if c == UInt8(ascii: "{") || c == UInt8(ascii: "[") { depth += 1 }
            else if c == UInt8(ascii: "}") || c == UInt8(ascii: "]") {
                if depth == 0 { break }
                depth -= 1
                if depth == 0 { return i + 1 }
            } else if depth == 0, c == UInt8(ascii: ",") || c <= 32 { break }
            i += 1
        }
        return i
    }

    private func elements(_ open: Int) -> [Int] {
        var out: [Int] = []
        var i = open + 1
        while true {
            JSONInsert.skipSpace(b, &i)
            guard i < b.count, b[i] != UInt8(ascii: "]") else { return out }
            out.append(i)
            i = end(i)
            JSONInsert.skipSpace(b, &i)
            guard i < b.count, b[i] == UInt8(ascii: ",") else { return out }
            i += 1
        }
    }

    private func member(_ open: Int, _ key: String) throws -> (index: Int, all: [(key: String, keyStart: Int, value: Int)])? {
        guard b[open] == UInt8(ascii: "{") else { throw Unreadable("a value is not an object") }
        let all = JSONInsert.members(b, open)
        let found = all.indices.filter { all[$0].key == key }
        guard found.count <= 1 else { throw Unreadable("\(key) appears twice") }
        return found.first.map { ($0, all) }
    }

    private func start(_ path: [Step]) throws -> Int {
        var at = rootStart
        for step in path {
            switch step {
            case let .key(k):
                guard let m = try member(at, k) else { throw Unreadable("\(k) is not there") }
                at = m.all[m.index].value
            case let .index(i):
                guard b[at] == UInt8(ascii: "["), elements(at).indices.contains(i) else { throw Unreadable("an entry is not there") }
                at = elements(at)[i]
            }
        }
        return at
    }

    func count(_ path: [Step]) throws -> Int { elements(try start(path)).count }

    func raw(_ path: [String], _ key: String) throws -> String? {
        guard let m = try member(try start(path.map { .key($0) }), key) else { return nil }
        let v = m.all[m.index].value
        return String(decoding: b[v..<end(v)], as: UTF8.self)
    }

    private func level(_ offset: Int) -> Int {
        var s = offset
        while s > 0, b[s - 1] != 10 { s -= 1 }
        var n = 0
        while s + n < b.count, b[s + n] == 32 || b[s + n] == 9 { n += 1 }
        return n / max(1, unit.utf8.count)
    }

    private func pad(_ level: Int) -> String { compact ? "" : newline + String(repeating: unit, count: level) }

    private func render(_ v: Value, _ level: Int) -> String {
        func block(_ items: [String], _ open: String, _ close: String) -> String {
            items.isEmpty ? open + close
                : open + items.map { pad(level + 1) + $0 }.joined(separator: ",") + pad(level) + close
        }
        switch v {
        case let .string(s): return Self.quote(s)
        case let .raw(s): return s
        case let .array(a): return block(a.map { render($0, level + 1) }, "[", "]")
        case let .object(o):
            return block(o.map { Self.quote($0.0) + (compact ? ":" : ": ") + render($0.1, level + 1) }, "{", "}")
        }
    }

    private mutating func replace(_ r: Range<Int>, _ s: String) { b.replaceSubrange(r, with: Array(s.utf8)) }

    /// After the last item of the container at `open`, or as its only one.
    private mutating func insert(at open: Int, lastEnd: Int?, lastStart: Int?, prefix: String = "", _ value: Value) {
        if let lastEnd, let lastStart {
            let lv = level(lastStart)
            let text = "," + pad(lv) + prefix + render(value, lv)
            replace(lastEnd..<lastEnd, text)
        } else {
            let lv = level(open)
            let close = end(open) - 1, text = pad(lv + 1) + prefix + render(value, lv + 1) + pad(lv)
            replace((open + 1)..<close, text)
        }
    }

    mutating func set(_ path: [String], _ key: String, _ value: Value) throws {
        let open = try start(path.map { .key($0) })
        if let m = try member(open, key) {
            let v = m.all[m.index].value
            replace(v..<end(v), render(value, level(m.all[m.index].keyStart)))
            return
        }
        let last = JSONInsert.members(b, open).last
        let colon = compact ? ":" : ": "
        let lastEnd = last.map { end($0.value) }
        insert(at: open, lastEnd: lastEnd, lastStart: last?.keyStart, prefix: Self.quote(key) + colon, value)
    }

    mutating func append(_ path: [String], _ key: String, _ value: Value) throws {
        let open = try start((path + [key]).map { .key($0) })
        guard b[open] == UInt8(ascii: "[") else { throw Unreadable("\(key) is not a list") }
        let last = elements(open).last
        let lastEnd = last.map { end($0) }
        insert(at: open, lastEnd: lastEnd, lastStart: last, value)
    }

    private mutating func cut(_ open: Int, _ spans: [(start: Int, end: Int)], _ i: Int) {
        let close = end(open) - 1
        if spans.count == 1 { replace((open + 1)..<close, "") }
        else if i == 0 { replace(spans[0].start..<spans[1].start, "") }
        else { replace(spans[i - 1].end..<spans[i].end, "") }
    }

    mutating func remove(_ path: [String], _ key: String) throws {
        let open = try start(path.map { .key($0) })
        guard let m = try member(open, key) else { return }
        cut(open, m.all.map { ($0.keyStart, end($0.value)) }, m.index)
    }

    mutating func removeElement(_ path: [Step], _ index: Int) throws {
        let open = try start(path)
        let all = elements(open)
        guard b[open] == UInt8(ascii: "["), all.indices.contains(index) else { throw Unreadable("an entry is not there") }
        cut(open, all.map { ($0, end($0)) }, index)
    }
}
