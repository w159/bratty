import CryptoKit
import Foundation
import BrattyPrivateFile

// Carries MCP servers and skills from one agent to others. `SyncPlanner` only reads; `SyncApplier`
// runs the steps it produced. Values of env variables and headers are never taken from the source.

public enum SyncChoice: Hashable, Sendable {
    case mcp(String)
    case skill(String)
    /// A settings key typed by the user; a nil value resets it.
    case setting(key: String, value: String?)
    case plugin(String)
    case agent(String)
    case hook(String)
}

public struct SyncStep: Sendable, Identifiable, Equatable {
    public enum Kind: Sendable, Equatable {
        case command([String])
        /// `old` is nil for a file that does not exist yet. `added` is the only part to show:
        /// `old` and `new` are the target's whole file, secrets included.
        case edit(path: String, old: String?, new: String, added: String)
        case copy(from: String, to: String)
        case trash(path: String)
        /// A shelf record: new, 0600 in 0700 folders. `text` may hold secrets and is never shown.
        case keep(path: String, text: String, what: String)
        /// Renames an entry. `link`: the text a link gets at its new place.
        case move(from: String, to: String, link: String?)
        /// Deletes a shelf record that has been put back or given up.
        case forget(path: String)
        /// Nothing runs: the user edits the file.
        case openFile(path: String)
        /// The library's links. `unlink` removes a link only while it still leads to `to`.
        case link(path: String, to: String)
        case unlink(path: String, to: String)
        /// The move of a library: a whole folder, links kept as links.
        case clone(from: String, to: String)
        /// A link is replaced in one rename, so its name is never missing.
        case relink(path: String, from: String, to: String)
    }

    /// Set for the library's steps, whose agents go beyond `AgentID`.
    var who: String?
    /// The edit of a list: put back when a later step fails.
    var rollback = false

    public internal(set) var id: Int
    public let target: AgentID
    public internal(set) var kind: Kind
    /// Said with the step: who else loses a removed skill.
    public internal(set) var note: String?
    /// An edit only: what it does to the file, when it is not an addition.
    var verb: String?
    /// An edit only: the file that gets written (symlinks followed).
    public internal(set) var realPath: String?
    /// `realPath` is outside the agent's folder: apply needs `allowOutside`.
    public internal(set) var outsideRoot = false
    /// An MCP removal only: the server must still be as previewed when it runs.
    var unchanged: Unchanged?
    /// The trash of an added original only: the library copy it must still equal.
    var copy: String?

    struct Unchanged: Sendable, Equatable {
        let name: String
        let file: String
        let codex: Bool
        /// The whole definition, values included; never shown.
        let fingerprint: String
    }

    public var summary: String {
        var text = base
        if outsideRoot, let realPath { text = "The real file is \(realPath), outside the agent's folder.\n" + text }
        if let note { text += "\n" + note }
        return text
    }

    private var base: String {
        let who = (self.who ?? target.rawValue) + ": "
        switch kind {
        case let .command(argv): return who + AgentCommand.display(argv)
        case let .edit(path, old, _, added): return who + (verb ?? (old == nil ? "create " : "add to ")) + path + "\n" + added
        case let .copy(from, to): return who + "copy folder \(from) to \(to)"
        case let .trash(path): return who + "move \(path) to the Trash"
        case let .openFile(path): return who + "change it yourself in \(path)"
        case let .keep(_, _, what): return who + "keep \(what) in Bratty's shelf, to switch it on again"
        case let .move(from, to, _): return who + "move \(from) to \(to)"
        case let .forget(path): return who + "drop the shelf record \((path as NSString).lastPathComponent)"
        case let .link(path, to): return who + "link \(path) to \(to)"
        case let .unlink(path, _): return who + "remove the link \(path)"
        case let .clone(from, to): return who + "copy folder \(from) to \(to)"
        case let .relink(path, _, to): return who + "point \(path) at \(to)"
        }
    }
}

public struct SyncPlan: Sendable, Equatable {
    public var steps: [SyncStep] = []
    /// What is not carried over, or is left for the user to do.
    public var gaps: [String] = []
    public init() {}

    mutating func add(_ target: AgentID, _ kind: SyncStep.Kind, note: String? = nil) {
        steps.append(SyncStep(id: steps.count, target: target, kind: kind, note: note))
        if case let .edit(path, _, new, _) = kind { Pending.current?.texts[resolve(path)] = new }
    }

    /// One edit per file: a later edit planned on top of an earlier one joins it.
    mutating func fold() {
        var out: [SyncStep] = []
        for var step in steps {
            if case let .edit(path, old, new, added) = step.kind,
               let i = out.firstIndex(where: { if case let .edit(p, _, n, _) = $0.kind { resolve(p) == resolve(path) && n == old } else { false } }),
               case let .edit(p, first, _, before) = out[i].kind {
                out[i].kind = .edit(path: p, old: first, new: new, added: before + "\n" + added)
                if out[i].verb != step.verb && first != nil { out[i].verb = "change " }
                out[i].rollback = out[i].rollback || step.rollback
                out[i].outsideRoot = out[i].outsideRoot || step.outsideRoot
                continue
            }
            step.id = out.count
            out.append(step)
        }
        steps = out
    }

    /// Several plans as one.
    public static func joined(_ plans: [SyncPlan]) -> SyncPlan {
        var out = plans.first ?? SyncPlan()
        plans.dropFirst().forEach { out.merge($0) }
        return out
    }

    mutating func gap(_ target: AgentID?, _ text: String) {
        let line = (target.map { $0.rawValue + ": " } ?? "") + text
        if !gaps.contains(line) { gaps.append(line) }
    }

    /// Appends another plan. A second edit of one file that was not planned on top of the first is left out.
    mutating func merge(_ other: SyncPlan) {
        for var step in other.steps {
            if case let .edit(path, old, _, _) = step.kind,
               case let .edit(_, _, last, _)? = steps.last(where: { if case let .edit(p, _, _, _) = $0.kind { p == path } else { false } })?.kind,
               last != old {
                gap(step.target, "\(path) is changed by an earlier step; preview this again after Apply.")
                continue
            }
            step.id = steps.count
            steps.append(step)
        }
        for line in other.gaps where !gaps.contains(line) { gaps.append(line) }
    }
}

struct MCPDefinition: Equatable {
    var command: [String] = []
    var url: String?
    var sse = false
    var envNames: [String] = []
    var headerNames: [String] = []
    var bearerEnv: String?
    var disabled = false
    /// Fields of the source that are not carried over.
    var extras: [String] = []

    func sameServer(as other: MCPDefinition) -> Bool { command == other.command && url == other.url }
}

public enum SyncPlanner {
    /// `replace`: a different copy in a target is replaced (MCP by the edit path; skills and agents
    /// go to the Trash first). Without it nothing existing is changed, settings aside.
    public static func plan(source: AgentID, targets: [AgentID], choices: [SyncChoice], replace: Bool = false,
                            roots: AgentRoots = AgentRoots()) -> SyncPlan {
        Pending.planning { draft(source: source, targets: targets, choices: choices, replace: replace, roots: roots) }
    }

    private static func draft(source: AgentID, targets: [AgentID], choices: [SyncChoice], replace: Bool,
                              roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        var servers: [String] = [], skills: [String] = [], settings: [(String, String?)] = []
        var agents: [String] = [], hookIDs: Set<String> = []
        for c in choices {
            switch c {
            case let .mcp(n): servers.append(n)
            case let .skill(n): skills.append(n)
            case let .setting(k, v): settings.append((k, v))
            case let .plugin(n): plan.gap(nil, "Plugin \(n) cannot be converted. Install it with the target's own plugin manager.")
            case let .agent(n): agents.append(n)
            case let .hook(n): hookIDs.insert(n)
            }
        }
        var definitions: [(String, MCPDefinition)] = []
        if !servers.isEmpty {
            do {
                let all = try read(source, roots)
                for name in servers.sorted() {
                    if let d = all[name], let ok = vetted(name, d, &plan) { definitions.append((name, ok)) }
                    else if all[name] == nil { plan.gap(nil, "MCP server \(name) was not found in \(source.rawValue).") }
                }
            } catch {
                plan.gap(nil, "The MCP servers of \(source.rawValue) cannot be read: \(reason(error))")
            }
        }
        // Settings first: a CLI command that follows rewrites the file it finds.
        for target in targets {
            for (k, v) in settings { plan.merge(ManagePlanner.setting(k, value: v, agent: target, roots: roots)) }
        }
        let found = agents.isEmpty ? [] : AgentScanner.scan(source, roots: roots).items(.agent)
        let hooks = ManagePlanner.hooks(source, roots: roots).filter { hookIDs.contains($0.id) }
        if hooks.count < hookIDs.count { plan.gap(nil, "A chosen hook was not found; refresh and try again.") }
        for target in targets where target != source {
            mcp(definitions, target, roots, replace, &plan)
            for name in skills.sorted() { skill(name, source, target, roots, replace, &plan) }
            for name in agents.sorted() {
                if let item = found.first(where: { $0.name == name }) {
                    plan.merge(ManagePlanner.copyAgent(item.path, from: source, to: target, roots: roots, replace: replace))
                } else {
                    plan.gap(nil, "Custom agent \(name) was not found in \(source.rawValue).")
                }
            }
            if !hooks.isEmpty { plan.merge(ManagePlanner.copyHooks(hooks, to: target, roots: roots)) }
        }
        return plan
    }

    /// Steps that move skill folders of `agent` to the Trash.
    public static func removal(of skills: [String], from agent: AgentID, roots: AgentRoots = AgentRoots()) -> SyncPlan {
        var plan = SyncPlan()
        for name in skills.sorted() {
            let found = sourceSkillDirs(agent, roots).map { $0 + "/" + name }.filter { plainName(name) && exists($0) }
            if found.isEmpty { plan.gap(agent, "skill \(name) was not found.") }
            for path in found {
                plan.add(agent, .trash(path: path), note: sharedWith(path, name, agent, roots))
                ManagePlanner.placeRemoval(&plan, path, agent, roots)
            }
        }
        return plan
    }

    /// Which other agents load the copy at `path`; nil when none does.
    static func sharedWith(_ path: String, _ name: String, _ agent: AgentID, _ roots: AgentRoots) -> String? {
        // The directory entry: a link in the last component is not followed.
        func entry(_ p: String) -> String {
            resolve((p as NSString).deletingLastPathComponent) + "/" + (p as NSString).lastPathComponent
        }
        // Trashing a link leaves its target: only readers of this very entry lose it.
        let isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
        let others = AgentID.allCases.filter { other in
            other != agent && readSkillDirs(other, roots).map { $0 + "/" + name }.contains {
                exists($0) && (entry($0) == entry(path) || (!isLink && resolve($0) == resolve(path)))
            }
        }
        guard !others.isEmpty else { return nil }
        return "Also read by \(others.map(\.rawValue).joined(separator: ", ")): they lose this skill too."
    }

    // MARK: MCP

    static func mcpPath(_ agent: AgentID, _ roots: AgentRoots) -> String {
        roots.mcpFile(agent) ?? roots.home + "/.\(agent.rawValue)/agent/mcp.json"
    }

    static func read(_ agent: AgentID, _ roots: AgentRoots) throws -> [String: MCPDefinition] {
        guard let text = try fileText(mcpPath(agent, roots)) else { return [:] }
        return agent == .codex ? try codex(text) : try json(text)
    }

    private static func json(_ text: String) throws -> [String: MCPDefinition] {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        else { throw Unreadable("not a JSON object") }
        guard let raw = o["mcpServers"] else { return [:] }
        guard let servers = raw as? [String: Any] else { throw Unreadable("mcpServers is not an object") }
        let off = o["disabledServers"] as? [String] ?? []
        var out: [String: MCPDefinition] = [:]
        for (name, v) in servers {
            var d = MCPDefinition()
            let def = v as? [String: Any] ?? [:]
            if let c = def["command"] as? String { d.command = [c] }
            if let args = def["args"] {
                if let a = args as? [String], !d.command.isEmpty { d.command += a } else { d.command = [] }
            }
            d.url = def["url"] as? String
            d.sse = def["type"] as? String == "sse"
            d.envNames = (def["env"] as? [String: Any])?.keys.sorted() ?? []
            d.headerNames = (def["headers"] as? [String: Any])?.keys.sorted() ?? []
            d.disabled = off.contains(name) || def["enabled"] as? Bool == false
            let known: Set = ["command", "args", "url", "type", "env", "headers", "enabled"]
            d.extras = def.keys.filter { !known.contains($0) }.sorted()
            out[name] = d
        }
        return out
    }

    private static func codex(_ text: String) throws -> [String: MCPDefinition] {
        let wanted: Set = ["command", "args", "url", "bearer_token_env_var", "env_vars"]
        let entries = try MiniTOML.read(text) { $0.count == 3 && $0[0] == "mcp_servers" && wanted.contains($0[2]) }
        var out: [String: MCPDefinition] = [:]
        var args: [String: [String]] = [:]
        for e in entries where e.path.count > 1 && e.path[0] == "mcp_servers" {
            let name = e.path[1]
            var d = out[name] ?? MCPDefinition()
            if e.path.count > 2 {
                switch e.path[2] {
                case "command": d.command = e.strings ?? []
                case "args": args[name] = e.strings
                case "url": d.url = e.strings?.first
                case "bearer_token_env_var": d.bearerEnv = e.strings?.first
                case "env_vars": d.envNames += e.strings ?? []
                case "env": if e.path.count > 3 { d.envNames.append(e.path[3]) }
                case "http_headers", "env_http_headers": if e.path.count > 3 { d.headerNames.append(e.path[3]) }
                case "enabled": d.disabled = e.flag == false
                default: d.extras.append(e.path[2])
                }
            }
            out[name] = d
        }
        for (name, a) in args where out[name]?.command.isEmpty == false { out[name]?.command += a }
        return out.mapValues { def in
            var d = def
            d.envNames = Set(d.envNames).sorted()
            d.headerNames = Set(d.headerNames).sorted()
            d.extras = Set(d.extras).sorted()
            return d
        }
    }

    static func fingerprint(_ name: String, _ text: String, codex: Bool) -> String? {
        if codex {
            let entries = (try? MiniTOML.read(text) { $0.count > 2 && $0[0] == "mcp_servers" && $0[1] == name }) ?? []
            let mine = entries.filter { $0.path.count > 1 && $0.path[0] == "mcp_servers" && $0.path[1] == name }
            guard !mine.isEmpty else { return nil }
            return mine.map { "\($0.path) \($0.strings ?? []) \($0.flag.map { "\($0)" } ?? "")" }.sorted().joined(separator: "\n")
        }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let server = (o["mcpServers"] as? [String: Any])?[name],
              let data = try? JSONSerialization.data(withJSONObject: server, options: [.sortedKeys, .fragmentsAllowed])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func unchanged(_ name: String, _ agent: AgentID, _ roots: AgentRoots) -> SyncStep.Unchanged? {
        let file = mcpPath(agent, roots), codex = agent == .codex
        guard let text = (try? fileText(file)) ?? nil, let print = fingerprint(name, text, codex: codex) else { return nil }
        return .init(name: name, file: file, codex: codex, fingerprint: print)
    }

    static func startsItself(_ name: String, _ target: AgentID, _ plan: inout SyncPlan) {
        plan.gap(target, "\(target.rawValue) starts MCP server \(name) by itself at its next start.")
    }

    /// nil (with the reason in the plan) for a definition that must not be copied.
    static func vetted(_ name: String, _ d: MCPDefinition, _ plan: inout SyncPlan) -> MCPDefinition? {
        func refuse(_ why: String) -> MCPDefinition? {
            plan.gap(nil, "MCP server \(AgentSecrets.mask(name)) is not copied: \(why)")
            return nil
        }
        guard name.wholeMatch(of: /[A-Za-z0-9_][A-Za-z0-9_.\-]*/) != nil else { return refuse("its name is not a plain word.") }
        if let url = d.url {
            guard let u = URLComponents(string: url), u.scheme == "http" || u.scheme == "https", u.host?.isEmpty == false
            else { return refuse("its URL is not an http(s) URL.") }
            if u.user != nil || u.password != nil || u.query != nil || u.fragment != nil || AgentSecrets.mask(url) != url
                || u.path.split(separator: "/").contains(where: { looksRandom($0) }) {
                return refuse("its URL holds credentials, a query string or a token.")
            }
        } else {
            guard d.command.first?.isEmpty == false else { return refuse("it has no usable command or URL.") }
            if holdsSecret(d.command) { return refuse("its arguments look like they hold a secret.") }
        }
        return d
    }

    /// Errs on the side of refusing: the user can add such a server by hand.
    static func holdsSecret(_ command: [String]) -> Bool {
        var valueNext = false, flag = false, userNext = false
        /// `name:password`; an empty password was read from somewhere else, and digits on both sides are ids.
        func login(_ s: Substring) -> Bool {
            s.wholeMatch(of: /[^:]*:.+/) != nil && s.wholeMatch(of: /\d+:\d+([;&|<>)`].*)?/) == nil
        }
        for (i, word) in command.enumerated() {
            if word.isEmpty { (valueNext, flag, userNext) = (false, false, false); continue }
            if valueNext || AgentSecrets.mask(word) != word || (flag && !word.hasPrefix("-")) { return true }
            if userNext && login(word[...]) { return true }
            if word.hasPrefix("-u") && login(word.dropFirst(2)) { return true }
            if let m = word.wholeMatch(of: /--(user|proxy-user)=(.*)/), login(m.2) { return true }
            // `-u`, also at the end of a bundle (`-fsSu`).
            userNext = word.wholeMatch(of: /-[A-Za-z]*[uU]|--user|--proxy-user/) != nil
            // Headers, in every spelling.
            if word.hasPrefix("-H") || word == "--header" || word.hasPrefix("--header=") { return true }
            if word.wholeMatch(of: /(-p|--password|--token|--api-key|--key)=.+/) != nil { return true }
            valueNext = ["-p", "--password", "--token", "--api-key", "--key"].contains(word)
            flag = word.wholeMatch(of: /(?i)--?[a-z\-]*(token|secret|password|passwd|key|auth)[a-z\-]*/) != nil
            // Shell punctuation ends a token too: `.../<token>;true`.
            if i > 0, word.split(whereSeparator: { "/=:@, ;()&|<>`".contains($0) }).contains(where: { looksRandom($0) }) {
                return true
            }
        }
        return false
    }

    /// A hook's command is a shell line. A value read from a file, the keychain or a variable is not one.
    static func hookHoldsSecret(_ command: String) -> Bool {
        let read = command.replacing(
            /\$\((cat|security find-(generic|internet)-password)\b[^()$`;|&]*\)|\$\{[A-Za-z_]\w*\}|\$[A-Za-z_]\w*/, with: "\"\"")
        if AgentSecrets.mask(read) != read { return true }
        func check(_ line: String, _ depth: Int) -> Bool {
            var words = (try? AgentCommand.words(line)) ?? line.split(whereSeparator: \.isWhitespace).map(String.init)
            // `mkdir -p` takes no password.
            for i in words.indices.dropFirst().reversed() where words[i] == "-p" && words[i - 1] == "mkdir" { words.remove(at: i) }
            if holdsSecret(words) { return true }
            // `sh -c '...'`
            return depth < 3 && words.contains { $0 != line && $0.contains(where: \.isWhitespace) && check($0, depth + 1) }
        }
        return check(read, 0)
    }

    /// 20 or more token characters that do not read as words: hex, base64, UUIDs, API keys.
    private static func looksRandom(_ s: Substring) -> Bool {
        guard s.count >= 20, s.wholeMatch(of: /[A-Za-z0-9_\-+=.~]+/) != nil else { return false }
        // Words, camelCase, versions ("v2", "sha256") and dates are not random.
        return s.split(whereSeparator: { "_-+=.~".contains($0) }).contains { part in
            part.count > 24 || part.wholeMatch(of: /(([A-Z]?[a-z]+)+|[A-Z]+)[0-9]{0,4}|[0-9]{1,8}/) == nil
        }
    }

    private static func mcp(_ definitions: [(String, MCPDefinition)], _ target: AgentID, _ roots: AgentRoots,
                            _ replace: Bool, _ plan: inout SyncPlan) {
        guard !definitions.isEmpty else { return }
        let path = mcpPath(target, roots)
        let present: [String: MCPDefinition]
        let old: String?
        do {
            present = try read(target, roots)
            old = try fileText(path)
        } catch {
            return plan.gap(target, "\(path) cannot be read (\(reason(error))); it is not changed.")
        }
        var entries: [(String, MCPDefinition)] = []
        var changed: [(String, MCPDefinition, was: MCPDefinition)] = []
        for (name, d) in definitions {
            if let have = present[name], have.sameServer(as: d) || !replace {
                plan.gap(target, have.sameServer(as: d) ? "already has MCP server \(name)."
                         : "has a different MCP server named \(name); it is not changed.")
                continue
            }
            if d.sse && target == .codex {
                plan.gap(target, "MCP server \(name) uses SSE, which codex does not support.")
                continue
            }
            if let have = present[name] {
                let before = plan.steps.count
                if target == .omp || target == .pi {
                    ManagePlanner.warnKept(name, have, target, &plan)
                    changed.append((name, d, have))
                } else {
                    ManagePlanner.replaceInPlace(name, d, was: have, agent: target, roots: roots, path: path, &plan)
                    guard plan.steps.count > before else { continue }
                }
            } else if target == .claude || target == .codex {
                do { plan.add(target, .command(try argv(name, d, target))) }
                catch {
                    plan.gap(target, "MCP server \(name): \((error as? AgentCommandError)?.message ?? "not possible")")
                    continue
                }
            } else {
                entries.append((name, d))
            }
            notes(name, d, target, &plan)
        }
        guard !entries.isEmpty || !changed.isEmpty else { return }
        do {
            var new = old
            var shown: [String] = []
            if !changed.isEmpty {
                var doc = try JSONSplice(old ?? "{}\n")
                for (name, d, have) in changed {
                    try ManagePlanner.replaceServer(name, d, was: have, in: &doc)
                    shown.append("\(name): \(d.url ?? AgentCommand.display(d.command))")
                }
                new = try doc.checked()
            }
            if !entries.isEmpty {
                let (text, added) = try JSONInsert.servers(entries, into: new)
                new = text
                shown.append(added)
            }
            plan.add(target, .edit(path: path, old: old, new: new ?? "", added: shown.joined(separator: "\n")))
            if !changed.isEmpty { plan.steps[plan.steps.count - 1].verb = "change in " }
            let real = resolve(path)
            plan.steps[plan.steps.count - 1].realPath = real
            plan.steps[plan.steps.count - 1].outsideRoot = !real.hasPrefix(resolve(roots.home) + "/.\(target.rawValue)/")
        } catch {
            plan.gap(target, "\(path) is not changed: \(reason(error))")
        }
    }

    static func argv(_ name: String, _ d: MCPDefinition, _ target: AgentID) throws -> [String] {
        guard let url = d.url else { return try AgentCommand.argv(.addStdio(name: name, command: d.command), agent: target) }
        var a = try AgentCommand.argv(.addHTTP(name: name, url: url), agent: target)
        if d.sse, let i = a.firstIndex(of: "http") { a[i] = "sse" }
        if target == .codex, let env = d.bearerEnv, env.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil {
            a += ["--bearer-token-env-var", env]
        }
        return a
    }

    private static func notes(_ name: String, _ d: MCPDefinition, _ target: AgentID, _ plan: inout SyncPlan) {
        startsItself(name, target, &plan)
        if !d.envNames.isEmpty {
            plan.gap(target, "set these env variables for \(name) yourself: \(d.envNames.joined(separator: ", ")).")
        }
        if !d.headerNames.isEmpty {
            plan.gap(target, "set these headers for \(name) yourself: \(d.headerNames.joined(separator: ", ")).")
        }
        if let env = d.bearerEnv, target != .codex {
            plan.gap(target, "set a bearer Authorization header for \(name) yourself (codex reads it from \(env)).")
        }
        if !d.extras.isEmpty {
            plan.gap(target, "these fields of \(name) are not carried over: \(d.extras.joined(separator: ", ")).")
        }
        if d.disabled { plan.gap(target, "\(name) is disabled in the source; the copy is enabled.") }
        if (d.command + [d.url ?? ""]).contains(where: { $0.contains("${") }) {
            plan.gap(target, "\(name) uses ${...}; check that \(target.rawValue) expands it.")
        }
    }

    // MARK: Skills

    static func sourceSkillDirs(_ a: AgentID, _ r: AgentRoots) -> [String] {
        switch a {
        case .claude: return [r.claudeDir + "/skills"]
        case .codex: return [r.codexDir + "/skills", r.home + "/.agents/skills"]
        case .omp: return [r.home + "/.omp/agent/skills"]
        case .pi: return [r.home + "/.pi/agent/skills", r.home + "/.agents/skills"]
        }
    }

    /// Every directory the agent loads skills from.
    static func readSkillDirs(_ a: AgentID, _ r: AgentRoots) -> [String] {
        a == .omp ? [.omp, .claude, .codex].flatMap { sourceSkillDirs($0, r) } : sourceSkillDirs(a, r)
    }

    /// The other agent's folder the agent loads this skill from; nil when it has its own copy, or none.
    public static func borrowed(_ name: String, by agent: AgentID, roots: AgentRoots) -> String? {
        let own = sourceSkillDirs(agent, roots)
        let has = { (dir: String) in exists(dir + "/" + name + "/SKILL.md") }
        return own.contains(where: has) ? nil : readSkillDirs(agent, roots).first { !own.contains($0) && has($0) }
    }

    static func targetSkillDir(_ a: AgentID, _ r: AgentRoots) -> String {
        a == .codex ? r.home + "/.agents/skills" : sourceSkillDirs(a, r)[0]
    }

    private static func skill(_ name: String, _ source: AgentID, _ target: AgentID, _ roots: AgentRoots,
                              _ replace: Bool, _ plan: inout SyncPlan) {
        guard plainName(name),
              let dir = sourceSkillDirs(source, roots).first(where: { exists($0 + "/\(name)/SKILL.md") })
        else { return plan.gap(nil, "Skill \(name) was not found in \(source.rawValue).") }
        let from = dir + "/" + name
        let reads = readSkillDirs(target, roots)
        if reads.contains(where: { resolve($0) == resolve(dir) }) {
            return plan.gap(target, "already reads skill \(name) from \(dir).")
        }
        do { try SkillFolder.check(from) }
        catch { return plan.gap(nil, "Skill \(name) is not copied: \(reason(error))") }
        // A dangling link of that name is not a skill: it makes room below.
        let found = reads.map { $0 + "/" + name }.filter { exists($0 + "/SKILL.md") }
        let own = sourceSkillDirs(target, roots).map { $0 + "/" + name }.filter(exists)
        if let other = found.first {
            if found.allSatisfy({ SkillFolder.same(from, $0) }) { return plan.gap(target, "already has skill \(name).") }
            // Another agent's copy that this one only reads is replaced there, not from here.
            guard replace, found.allSatisfy({ own.contains($0) || SkillFolder.same(from, $0) }) else {
                return plan.gap(target, "has a different skill named \(name) at \(other); it is not overwritten.")
            }
        }
        let to = own.first ?? targetSkillDir(target, roots) + "/" + name
        if own.contains(where: { resolve(from) == resolve($0) || resolve(from).hasPrefix(resolve($0) + "/") }) {
            return plan.gap(target, "skill \(name) is the same folder there.")
        }
        for path in own { plan.add(target, .trash(path: path), note: sharedWith(path, name, target, roots)) }
        plan.add(target, .copy(from: from, to: to))
        ManagePlanner.place(&plan, entryPath(to), target, roots)
    }
}

// MARK: Apply

public struct SyncError: Error, Equatable, Sendable {
    public let message: String
}

public struct SyncOutcome: Sendable, Equatable {
    public var done: [String] = []
    public var failure: String?
    public var notRun: [String] = []
}

public struct SyncApplier: Sendable {
    let environment: [String: String]
    /// Returns where the item went, so a failed replacement can bring it back.
    let trash: @Sendable (URL) throws -> URL?

    public init(environment: [String: String] = ProcessInfo.processInfo.environment,
                trash: @escaping @Sendable (URL) throws -> URL? = {
                    var out: NSURL?
                    try FileManager.default.trashItem(at: $0, resultingItemURL: &out)
                    return out as URL?
                }) {
        self.environment = environment
        self.trash = trash
    }

    /// `$BRATTY_STATE_DIR/sync-pristine`, else below Application Support.
    var backupDirectory: String {
        if let d = environment["BRATTY_STATE_DIR"], !d.isEmpty { return d + "/sync-pristine" }
        return (environment["HOME"] ?? NSHomeDirectory()) + "/Library/Application Support/bratty/sync-pristine"
    }

    /// Runs the steps in order and stops at the first failure. Open File steps are left to the user.
    /// `allowOutside`: the user confirmed the real paths of edits that leave the agent's folder.
    public func apply(_ plan: SyncPlan, allowOutside: Bool = false) async -> SyncOutcome {
        var out = SyncOutcome()
        // The old copies moved away for the replacement that is under way.
        var trashed: [(step: SyncStep, path: String, at: URL?)] = []
        // With no library of its own, Bratty writes nothing into a folder that homes only link into.
        let roots = AgentRoots(environment: environment)
        let foreign = AgentLibrary.locate(roots: roots) == nil ? AgentLibrary.found(roots: roots).map { resolve($0.root) } : nil
        for step in plan.steps {
            if case .openFile = step.kind { continue }
            if out.failure != nil {
                out.notRun.append(step.summary)
                continue
            }
            do {
                if step.outsideRoot && !allowOutside {
                    throw SyncError(message: "the real file is outside the agent's folder and was not confirmed")
                }
                if step.who == nil, let foreign, let path = written(step).first(where: { $0.hasPrefix(foreign + "/") }) {
                    throw SyncError(message: "\(path) belongs to \(foreign); move the library into Bratty to change it")
                }
                if trashed.last?.step.target != step.target { trashed = [] }
                let moved = try await run(step)
                if case let .trash(path) = step.kind { trashed.append((step, path, moved)) } else { trashed = [] }
                out.done.append(step.summary)
            } catch {
                out.failure = step.summary + "\n" + reason(error)
                dropUnusedRecords(plan.steps.prefix(while: { $0.id != step.id }), &out)
                let replacing: Bool
                switch step.kind {
                case .copy, .link, .edit(_, nil, _, _): replacing = true
                case .trash: replacing = plan.steps.contains {
                        if case .copy = $0.kind { $0.target == step.target } else { false }
                    }
                default: replacing = false
                }
                // The list was written first: the home did not follow, so it goes back.
                for done in plan.steps.prefix(while: { $0.id != step.id }) where done.rollback {
                    guard case let .edit(path, old?, new, _) = done.kind, (try? fileText(path)) == new,
                          (try? PrivateFile.replace(URL(fileURLWithPath: resolve(path)), Data(old.utf8),
                                                    mode: PrivateFile.mode(of: resolve(path)) ?? 0o600)) != nil
                    else { continue }
                    out.failure! += "\n\(path) was put back."
                    out.done.removeAll { $0 == done.summary }
                }
                // What this run made only for a list that was put back goes again, unless it is the last copy.
                defer {
                    let done = plan.steps.prefix(while: { $0.id != step.id })
                    let lost = done.contains { if case let .trash(p) = $0.kind { !exists(p) } else { false } }
                    var stuck = false
                    // Newest first: a split's item links go before the folder link comes back.
                    for made in done.reversed() where made.rollback {
                        let fm = FileManager.default
                        switch made.kind {
                        case let .copy(_, to) where !lost: try? fm.removeItem(atPath: to)
                        case let .clone(_, to):
                            if stuck {
                                out.failure! += "\n\(to) was kept: a link still leads there."
                                continue
                            }
                            try? fm.removeItem(atPath: to)
                            // Only the folders the move made, and only when empty.
                            let root = (to as NSString).deletingLastPathComponent
                            for dir in [root + "/registry", root + "/.state", root] { rmdir(dir) }
                        case let .relink(path, from, to) where (try? fm.destinationOfSymbolicLink(atPath: path)) == to:
                            if (try? replaceLink(path, with: from)) == nil {
                                stuck = true
                                out.failure! += "\n\(path) was not put back; it led to \(from)."
                                continue
                            }
                        case let .edit(path, nil, new, _) where !lost && (try? fileText(path)) == new:
                            try? fm.removeItem(atPath: path)
                        case let .link(path, to) where (try? fm.destinationOfSymbolicLink(atPath: path)) == to:
                            unlink(path)
                        case let .unlink(path, to):
                            // Takes the folder the split made only when it is empty.
                            rmdir(path)
                            if (try? fm.createSymbolicLink(atPath: path, withDestinationPath: to)) == nil {
                                out.failure! += "\n\(path) was not put back; it led to \(to)."
                                continue
                            }
                            out.failure! += "\n\(path) was put back."
                        default: continue
                        }
                        out.done.removeAll { $0 == made.summary }
                    }
                }
                guard replacing else { continue }
                for old in trashed where old.step.target == step.target {
                    if let at = old.at, !exists(old.path),
                       (try? FileManager.default.moveItem(atPath: at.path, toPath: old.path)) != nil {
                        out.failure! += "\nThe old \(old.path) was put back."
                        out.done.removeAll { $0 == old.step.summary }
                    } else {
                        out.failure! += "\nThe old \(old.path) is in the Trash."
                    }
                }
            }
        }
        return out
    }

    /// A shelf record of something still in its place would put a second copy back later.
    /// It goes only while what it holds is also where it came from.
    private func dropUnusedRecords(_ done: ArraySlice<SyncStep>, _ out: inout SyncOutcome) {
        for kept in done {
            guard case let .keep(path, text, _) = kept.kind,
                  let r = try? JSONDecoder().decode(ShelfRecord.self, from: Data(text.utf8)) else { continue }
            let unused: Bool
            if let held = r.held {
                unused = exists(r.origin) && !exists(held)
            } else {
                let cut = done.contains { if case let .edit(p, _, _, _) = $0.kind { p == resolve(r.origin) } else { false } }
                unused = !cut && r.raw.map { ((try? fileText(r.origin)) ?? nil)?.contains($0) == true } == true
            }
            if unused, (try? FileManager.default.removeItem(atPath: path)) != nil { out.done.removeAll { $0 == kept.summary } }
        }
    }

    /// The result is where a trashed item went.
    @discardableResult
    func run(_ step: SyncStep) async throws -> URL? {
        let fm = FileManager.default
        switch step.kind {
        case let .command(argv):
            if let check = step.unchanged {
                guard let text = try fileText(check.file),
                      SyncPlanner.fingerprint(check.name, text, codex: check.codex) == check.fingerprint
                else { throw SyncError(message: "\(check.name) changed since the preview") }
                try backUp(resolve(check.file), text)
            }
            // A plugin install can take a while.
            let r = await AgentRunner.run(argv, environment: environment, timeout: 300)
            if r.status != 0 {
                throw SyncError(message: (r.status.map { "exit \($0)" } ?? "did not finish") + "\n" + r.output)
            }
        case let .edit(path, old, new, _):
            guard try fileText(path) == old else { throw SyncError(message: "\(path) changed since the preview") }
            let real = URL(fileURLWithPath: resolve(path))
            // A link moved since the preview would write somewhere the user never saw.
            if let shown = step.realPath, shown != real.path { throw SyncError(message: "\(path) changed since the preview") }
            try fm.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let old { try backUp(real.path, old) }
            try PrivateFile.replace(real, Data(new.utf8), mode: PrivateFile.mode(of: real.path) ?? 0o600)
        case let .copy(from, to):
            try SkillFolder.check(from)
            guard !exists(to) else { throw SyncError(message: "\(to) appeared since the preview") }
            if let shown = step.realPath, shown != entryPath(to) { throw SyncError(message: "\(to) changed since the preview") }
            let parent = (to as NSString).deletingLastPathComponent
            try fm.createDirectory(atPath: parent, withIntermediateDirectories: true)
            let tmp = parent + "/.bratty-sync-" + UUID().uuidString
            defer { try? fm.removeItem(atPath: tmp) }
            try fm.copyItem(atPath: resolve(from), toPath: tmp)
            // Fails when the destination exists: nothing is overwritten.
            try fm.moveItem(atPath: tmp, toPath: to)
        case let .trash(path):
            if let copy = step.copy, !fm.contentsEqual(atPath: path, andPath: copy) {
                throw SyncError(message: "\(path) changed since the preview")
            }
            return try trash(URL(fileURLWithPath: path))
        case let .keep(path, text, _):
            try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try PrivateFile.create(URL(fileURLWithPath: path), Data(text.utf8), mode: 0o600)
        case let .move(from, to, link):
            guard exists(from), !exists(to) else { throw SyncError(message: "\(from) or \(to) changed since the preview") }
            if let shown = step.realPath, shown != entryPath(from), shown != entryPath(to) {
                throw SyncError(message: "\(from) changed since the preview")
            }
            if let link {
                // Only the link the preview saw may go: a folder put there since would be lost.
                func target(_ text: String, at: String) -> String {
                    resolve(text.hasPrefix("/") ? text : (at as NSString).deletingLastPathComponent + "/" + text)
                }
                guard let now = try? fm.destinationOfSymbolicLink(atPath: from),
                      now == link || target(now, at: from) == target(link, at: to)
                else { throw SyncError(message: "\(from) changed since the preview") }
            }
            try fm.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            if let link {
                try fm.createSymbolicLink(atPath: to, withDestinationPath: link)
                // unlink() never takes a folder.
                if unlink(from) != 0 {
                    unlink(to)
                    throw SyncError(message: "\(from) changed since the preview")
                }
            } else {
                try fm.moveItem(atPath: from, toPath: to)
            }
        case let .forget(path):
            try fm.removeItem(atPath: path)
        case let .link(path, to):
            guard !exists(path) else { throw SyncError(message: "\(path) appeared since the preview") }
            try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: path, withDestinationPath: to)
        case let .unlink(path, to):
            guard (try? fm.destinationOfSymbolicLink(atPath: path)) == to
            else { throw SyncError(message: "\(path) changed since the preview") }
            try fm.removeItem(atPath: path)
        case let .clone(from, to):
            guard !exists(to) else { throw SyncError(message: "\(to) appeared since the preview") }
            let parent = (to as NSString).deletingLastPathComponent
            try fm.createDirectory(atPath: parent, withIntermediateDirectories: true)
            let tmp = parent + "/.bratty-sync-" + UUID().uuidString
            defer { try? fm.removeItem(atPath: tmp) }
            // Clones on APFS.
            try fm.copyItem(atPath: from, toPath: tmp)
            try fm.moveItem(atPath: tmp, toPath: to)
        case let .relink(path, from, to):
            guard (try? fm.destinationOfSymbolicLink(atPath: path)) == from
            else { throw SyncError(message: "\(path) changed since the preview") }
            try replaceLink(path, with: to)
        case .openFile:
            break
        }
        return nil
    }

    private func replaceLink(_ path: String, with to: String) throws {
        let tmp = (path as NSString).deletingLastPathComponent + "/.bratty-sync-" + UUID().uuidString
        try FileManager.default.createSymbolicLink(atPath: tmp, withDestinationPath: to)
        guard rename(tmp, path) == 0 else {
            unlink(tmp)
            throw SyncError(message: "\(path) cannot be replaced")
        }
    }

    /// The entries a step changes.
    private func written(_ step: SyncStep) -> [String] {
        switch step.kind {
        case let .edit(path, _, _, _): [resolve(path)]
        case let .copy(_, to), let .clone(_, to): [entryPath(to)]
        case let .trash(path), let .link(path, _), let .unlink(path, _), let .relink(path, _, _): [entryPath(path)]
        case let .move(from, to, _): [entryPath(from), entryPath(to)]
        case .command, .keep, .forget, .openFile: []
        }
    }

    /// The first original of each file is kept. Later changes leave it and write the version they
    /// are about to change to one rolling `.previous` copy.
    private func backUp(_ path: String, _ text: String) throws {
        let fm = FileManager.default
        let key = SHA256.hash(data: Data(path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let file = URL(fileURLWithPath: backupDirectory + "/" + key + "-" + (path as NSString).lastPathComponent)
        if exists(file.path) {
            return try PrivateFile.replace(file.appendingPathExtension("previous"), Data(text.utf8), mode: 0o600)
        }
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try PrivateFile.create(file, Data(text.utf8), mode: 0o600)
    }
}

// MARK: Files

/// What the plan under way will have written, so a later part of it plans on top of that.
final class Pending: @unchecked Sendable {
    @TaskLocal static var current: Pending?
    var texts: [String: String] = [:]

    static func planning(_ body: () -> SyncPlan) -> SyncPlan {
        if current != nil { return body() }
        var plan = $current.withValue(Pending()) { body() }
        plan.fold()
        return plan
    }
}

func reason(_ error: Error) -> String {
    (error as? Unreadable)?.message ?? (error as? SyncError)?.message ?? error.localizedDescription
}

func plainName(_ name: String) -> Bool {
    !name.isEmpty && !name.hasPrefix(".") && !name.hasPrefix("-") && !name.contains("/")
}

/// Whether something (a dangling link included) is at `path`.
func exists(_ path: String) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: path)) != nil
}

/// The real folder of `path` with its last component as it is (a link there is not followed).
func entryPath(_ path: String) -> String {
    resolve((path as NSString).deletingLastPathComponent) + "/" + (path as NSString).lastPathComponent
}

/// The real path, also for a path whose tail does not exist yet or a dangling link.
func resolve(_ path: String, depth: Int = 0) -> String {
    if let p = realpath(path, nil) {
        defer { free(p) }
        return String(cString: p)
    }
    let ns = path as NSString
    let parent = ns.deletingLastPathComponent
    guard depth < 40, parent != path, !parent.isEmpty else { return path }
    if let link = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
        return resolve(link.hasPrefix("/") ? link : parent + "/" + link, depth: depth + 1)
    }
    return (resolve(parent, depth: depth + 1) as NSString).appendingPathComponent(ns.lastPathComponent)
}

/// nil when there is no file; throws for anything but a readable UTF-8 regular file.
func fileText(_ path: String) throws -> String? {
    if let planned = Pending.current?.texts[resolve(path)] { return planned }
    guard exists(path) else { return nil }
    let real = resolve(path)
    let a = try? FileManager.default.attributesOfItem(atPath: real)
    guard a?[.type] as? FileAttributeType == .typeRegular, (a?[.size] as? Int ?? .max) <= 20_000_000,
          let data = FileManager.default.contents(atPath: real) else { throw Unreadable("cannot be read") }
    let text = String(decoding: data, as: UTF8.self)
    guard Data(text.utf8) == data else { throw Unreadable("not UTF-8") }
    return text
}

enum SkillFolder {
    /// Refuses links that are absolute, dangling or lead out of the folder.
    static func check(_ folder: String) throws {
        let fm = FileManager.default
        let root = resolve(folder)
        guard let walk = fm.enumerator(atPath: root) else { throw SyncError(message: "the folder cannot be read") }
        for case let rel as String in walk {
            guard let link = try? fm.destinationOfSymbolicLink(atPath: root + "/" + rel) else { continue }
            let real = resolve(root + "/" + rel)
            guard !link.hasPrefix("/"), real.hasPrefix(root + "/"), fm.fileExists(atPath: real) else {
                throw SyncError(message: "the link \(rel) leaves the folder")
            }
        }
    }

    static func same(_ a: String, _ b: String) -> Bool {
        let fm = FileManager.default
        func listing(_ dir: String) -> [String] {
            (fm.enumerator(atPath: dir)?.compactMap { $0 as? String } ?? [])
                .filter { ($0 as NSString).lastPathComponent != ".DS_Store" }.sorted()
        }
        let x = resolve(a), y = resolve(b)
        let names = listing(x)
        return names == listing(y) && names.allSatisfy { rel in
            let p = x + "/" + rel, q = y + "/" + rel
            let link = try? fm.destinationOfSymbolicLink(atPath: p)
            if link != (try? fm.destinationOfSymbolicLink(atPath: q)) { return false }
            var dir: ObjCBool = false
            if link != nil || (fm.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue) { return true }
            return fm.contentsEqual(atPath: p, andPath: q)
        }
    }
}

/// Adds members to `mcpServers` of a JSON document by splicing text in: every other byte stays.
enum JSONInsert {
    static func servers(_ entries: [(String, MCPDefinition)], into old: String?) throws -> (new: String, added: String) {
        let text = old ?? "{}\n"
        var b = Array(text.utf8)
        guard (try? JSONSerialization.jsonObject(with: Data(b))) is [String: Any] else { throw Unreadable("not a JSON object") }
        var i = b.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        skipSpace(b, &i)
        let root = i
        let top = members(b, root)
        let found = top.filter { $0.key == "mcpServers" }
        guard found.count <= 1 else { throw Unreadable("mcpServers appears twice") }

        let newline = text.utf8.contains(13) ? "\r\n" : "\n"
        var unit = "  "
        var compact = false
        if let first = top.first {
            let gap = b[(root + 1)..<first.keyStart]
            if let nl = gap.lastIndex(of: 10) { unit = String(decoding: b[(nl + 1)..<first.keyStart], as: UTF8.self) }
            else { compact = true }
        }
        func pad(_ level: Int) -> String { compact ? "" : newline + String(repeating: unit, count: level) }
        let colon = compact ? ":" : ": "
        func block(_ items: [String], _ level: Int, _ open: String, _ close: String) -> String {
            open + items.map { pad(level + 1) + $0 }.joined(separator: ",") + pad(level) + close
        }
        func server(_ name: String, _ d: MCPDefinition) -> String {
            var fields: [(String, String)] = []
            if let url = d.url {
                fields = [("type", quote(d.sse ? "sse" : "http")), ("url", quote(url))]
            } else {
                fields = [("command", quote(d.command.first ?? ""))]
                if d.command.count > 1 { fields.append(("args", block(d.command.dropFirst().map(quote), 3, "[", "]"))) }
            }
            return quote(name) + colon + block(fields.map { quote($0.0) + colon + $0.1 }, 2, "{", "}")
        }
        let added = entries.map { server($0.0, $0.1) }

        /// Puts `items` first in the object starting at `open`.
        func splice(_ items: [String], at open: Int, level: Int) {
            var j = open + 1
            skipSpace(b, &j)
            let joined = items.map { pad(level + 1) + $0 }.joined(separator: ",")
            if b[j] == UInt8(ascii: "}") {
                b.replaceSubrange((open + 1)..<j, with: Array((joined + pad(level)).utf8))
            } else {
                b.insert(contentsOf: Array((joined + ",").utf8), at: open + 1)
            }
        }
        if let servers = found.first {
            guard b[servers.value] == UInt8(ascii: "{") else { throw Unreadable("mcpServers is not an object") }
            splice(added, at: servers.value, level: 1)
        } else {
            splice([quote("mcpServers") + colon + block(added, 1, "{", "}")], at: root, level: 0)
        }
        guard (try? JSONSerialization.jsonObject(with: Data(b))) is [String: Any] else { throw Unreadable("the edit failed") }
        return (String(decoding: b, as: UTF8.self), added.joined(separator: ","))
    }

    static func quote(_ s: String) -> String {
        let d = try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: d ?? Data("\"\"".utf8), as: UTF8.self)
    }

    static func skipSpace(_ b: [UInt8], _ i: inout Int) {
        while i < b.count, [9, 10, 13, 32].contains(b[i]) { i += 1 }
    }

    static func stringEnd(_ b: [UInt8], _ start: Int) -> Int {
        var i = start + 1
        while i < b.count, b[i] != UInt8(ascii: "\"") { i += b[i] == UInt8(ascii: "\\") ? 2 : 1 }
        return i + 1
    }

    /// Top members of the object at `open` in an already validated document.
    static func members(_ b: [UInt8], _ open: Int) -> [(key: String, keyStart: Int, value: Int)] {
        var out: [(String, Int, Int)] = []
        var i = open + 1
        while true {
            skipSpace(b, &i)
            guard i < b.count, b[i] == UInt8(ascii: "\"") else { return out }
            let start = i
            i = stringEnd(b, i)
            let key = (try? JSONSerialization.jsonObject(with: Data(b[start..<i]), options: .fragmentsAllowed)) as? String
            skipSpace(b, &i)
            i += 1 // ":"
            skipSpace(b, &i)
            out.append((key ?? "", start, i))
            // Over the value, to the comma or the closing brace.
            var depth = 0
            while i < b.count {
                let c = b[i]
                if c == UInt8(ascii: "\"") {
                    i = stringEnd(b, i)
                    continue
                }
                if c == UInt8(ascii: "{") || c == UInt8(ascii: "[") { depth += 1 }
                if c == UInt8(ascii: "}") || c == UInt8(ascii: "]") {
                    if depth == 0 { return out }
                    depth -= 1
                }
                if c == UInt8(ascii: ","), depth == 0 { break }
                i += 1
            }
            i += 1
        }
    }
}
