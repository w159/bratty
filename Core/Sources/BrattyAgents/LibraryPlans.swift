import CryptoKit
import Foundation

/// One item in one home: a link to the source, a copy of it, or a file rendered from it.
struct Placement {
    let dest: String
    let source: String
    /// The rendered text; nil for a link or a copy.
    var content: String?
    var copy = false
    var cls: String
    var id: String
    var mode: String { content != nil ? "render" : copy ? "copy" : "symlink" }
}

/// `stale`: ours and safe to redo. `foreign`: someone else's or edited by hand, never deleted.
enum Found { case ok, absent, stale, foreign }

func sha256(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }

extension Contents {
    func placement(_ asset: Asset, _ spec: TargetSpec) -> Placement {
        let kind = asset.id.kind
        if kind == .agent, let ext = spec.render {
            var p = Placement(dest: spec.home + "/agents/" + asset.id.name + ext, source: asset.path,
                              cls: kind.plural, id: asset.id.name)
            p.content = render(asset, spec.target)
            return p
        }
        let name = (asset.source as NSString).lastPathComponent
        return Placement(dest: spec.home + "/" + kind.plural + "/" + name, source: asset.path,
                         copy: copies(spec.target), cls: kind.plural, id: name)
    }

    func inside(_ path: String) -> Bool { resolve(path).hasPrefix(resolve(root) + "/") }

    func inspect(_ p: Placement) -> Found {
        let folder = (p.dest as NSString).deletingLastPathComponent
        // A folder that is one link into the library shows the sources themselves.
        if isLink(folder) && inside(folder) {
            return p.content == nil && exists(p.dest) && resolve(p.dest) == resolve(p.source) ? .ok : .absent
        }
        guard exists(p.dest) else { return .absent }
        if let content = p.content {
            guard !isLink(p.dest), let text = (try? fileText(p.dest)) ?? nil else { return .foreign }
            if text == content { return .ok }
            let ours = deployments.contains { $0["path"] as? String == p.dest && $0["hash"] as? String == sha256(text) }
            return ours ? .stale : .foreign
        }
        if isLink(p.dest) {
            if resolve(p.dest) == resolve(p.source) { return .ok }
            return inside(p.dest) ? .stale : .foreign
        }
        return p.copy && SkillFolder.same(p.dest, p.source) ? .ok : .foreign
    }

    /// The text of a rendered agent file, as osprey's render.ts writes it.
    func render(_ asset: Asset, _ target: LibraryTarget) -> String {
        let text = ((try? fileText(asset.path)) ?? nil) ?? ""
        var front: [String: String] = [:]
        var body = text
        let lines = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            var key: String?
            for line in lines[1..<end] {
                if let m = line.wholeMatch(of: /([A-Za-z_][\w-]*):\s*(.*)/) {
                    key = String(m.1)
                    front[key!] = String(m.2).replacing(/^['"]|['"]$/, with: "")
                } else if let key, line.first?.isWhitespace == true, !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    front[key]! += " " + line.trimmingCharacters(in: .whitespaces)
                }
            }
            body = lines[(end + 1)...].joined(separator: "\n")
        }
        let id = asset.id.name, description = front["description"] ?? ""
        if target == .codex {
            let escaped = body.replacing("\\", with: "\\\\").replacing("\"\"\"", with: "\\\"\\\"\\\"")
            return ["name = \(toml(id.replacing("-", with: "_")))", "description = \(toml(description))",
                    "model_reasoning_effort = \"medium\"", "sandbox_mode = \"workspace-write\"",
                    "developer_instructions = \"\"\"", escaped, "\"\"\""].joined(separator: "\n") + "\n"
        }
        let title = id.split(separator: "-", omittingEmptySubsequences: false)
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        var out = ["---", "name: \(asset.displayName ?? front["name"] ?? title)", "description: \(description)"]
        if let tools = asset.tools?.joined(separator: ", ") ?? front["tools"], !tools.isEmpty { out.append("tools: \(tools)") }
        return (out + ["---", ""]).joined(separator: "\n") + body
    }

    private func toml(_ s: String) -> String {
        "\"" + s.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
    }

    // MARK: MCP

    /// The server as this agent's file holds it; secrets stay `${VAR}` references.
    func entry(_ name: String, _ target: LibraryTarget) -> [String: Any] {
        let s = servers[name] ?? [:]
        let command = s["command"] as? String
        let remote = s["remote"] as? [String: Any]
        let url = s["url"] as? String ?? remote?["url"] as? String ?? ""
        let args = s["args"] as? [Any] ?? [], env = s["env"] as? [String: Any] ?? [:]
        var headers = s["headers"] as? [String: Any] ?? [:]
        let bearer = s["bearerTokenEnvVar"] as? String
        var e: [String: Any] = [:]
        if target == .opencode {
            e = ["type": command == nil ? "remote" : "local", "enabled": true]
            if let command { e["command"] = [command] + args; if !env.isEmpty { e["environment"] = env } }
            else { e["url"] = url; if !headers.isEmpty { e["headers"] = headers }
                if let bearer { e["authorization"] = "Bearer {env:\(bearer)}" } }
            return e
        }
        if let command {
            e = ["command": command, "args": args]
            if !env.isEmpty { e["env"] = env }
            if target == .omp || target == .vscode { e["type"] = "stdio" }
            if target == .copilot { e["type"] = "local"; e["tools"] = s["toolAllow"] ?? ["*"] }
            return e
        }
        e["url"] = url
        if target == .omp || target == .vscode || target == .copilot { e["type"] = "http" }
        if target == .copilot { e["tools"] = s["toolAllow"] ?? ["*"] }
        if let bearer {
            if target == .omp || target == .pi {
                if !headers.keys.contains(where: { $0.lowercased() == "authorization" }) {
                    headers["Authorization"] = "Bearer ${\(bearer)}"
                }
            } else if target != .claude {
                e["authorization"] = "Bearer ${\(bearer)}"
            }
        }
        if !headers.isEmpty { e["headers"] = headers }
        if target == .pi, let oauth = s["oauth"] ?? remote?["oauth"] { e["oauth"] = oauth }
        return e
    }

    func codexBlock(_ name: String) -> String {
        let s = servers[name] ?? [:]
        let key = name.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil ? name : toml(name)
        var out = ["[mcp_servers.\(key)]"]
        if let command = s["command"] as? String {
            out.append("command = \(toml(command))")
            let args = s["args"] as? [String] ?? []
            if !args.isEmpty { out += ["args = ["] + args.map { "    \(toml($0))," } + ["]"] }
            for (k, v) in (s["env"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
                out.append("env.\(k) = \(toml("\(v)"))")
            }
        } else {
            out.append("url = \(toml(s["url"] as? String ?? (s["remote"] as? [String: Any])?["url"] as? String ?? ""))")
            out.append("transport = \"streamable_http\"")
            if let b = s["bearerTokenEnvVar"] as? String { out.append("bearer_token_env_var = \(toml(b))") }
            let headers = s["headers"] as? [String: Any] ?? [:]
            if !headers.isEmpty {
                out.append("[mcp_servers.\(key).http_headers]")
                out += headers.sorted { $0.key < $1.key }.map { "\($0.key) = \(toml("\($0.value)"))" }
            }
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// The lines of one server's tables in a config.toml (subtables included).
    func codexRange(_ name: String, _ lines: [String]) -> Range<Int>? {
        let heads = ["[mcp_servers.\(name)", "[mcp_servers.\(toml(name))"]
        func mine(_ l: String) -> Bool { heads.contains { l.hasPrefix($0 + "]") || l.hasPrefix($0 + ".") } }
        guard let start = lines.firstIndex(where: mine) else { return nil }
        var end = start + 1
        while end < lines.count, !lines[end].hasPrefix("[") || mine(lines[end]) { end += 1 }
        // Blank lines and comments before the next table belong to it.
        while end > start + 1, lines[end - 1].isEmpty || lines[end - 1].hasPrefix("#") { end -= 1 }
        return start..<end
    }

    /// Over every file of the agent: there only when all of them hold it.
    func mcpFound(_ name: String, _ spec: TargetSpec) -> Found {
        let all = spec.mcpFiles.map { mcpFound(name, spec, $0) }
        if all.contains(.foreign) { return .foreign }
        if all.allSatisfy({ $0 == .ok }) && !all.isEmpty { return .ok }
        return all.contains(.ok) && !wanted(LibraryID(kind: .mcp, name: name), spec) ? .ok : .absent
    }

    func mcpFound(_ name: String, _ spec: TargetSpec, _ file: String) -> Found {
        guard let mcp = spec.mcp, let text = (try? fileText(file)) ?? nil else { return .absent }
        if spec.target == .codex {
            let lines = text.components(separatedBy: "\n")
            guard let r = codexRange(name, lines) else {
                // Defined inline or by dotted keys: there, and not ours to add a second time.
                let entries = (try? MiniTOML.read(text) { $0.count > 1 && $0[0] == "mcp_servers" && $0[1] == name }) ?? []
                return entries.contains { $0.path.count > 1 && $0.path[0] == "mcp_servers" && $0.path[1] == name } ? .foreign : .absent
            }
            func clean(_ l: [String]) -> [String] { l.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            return clean(Array(lines[r])) == clean(codexBlock(name).components(separatedBy: "\n")) ? .ok : .foreign
        }
        guard let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .json5Allowed)) as? [String: Any],
              let has = (o[mcp.key] as? [String: Any])?[name] as? [String: Any] else { return .absent }
        return NSDictionary(dictionary: has).isEqual(to: entry(name, spec.target)) ? .ok : .foreign
    }
}

// MARK: Plans

private func jsonValue(_ v: Any) -> JSONSplice.Value {
    if let d = v as? [String: Any] { return .object(d.sorted { $0.key < $1.key }.map { ($0.key, jsonValue($0.value)) }) }
    if let a = v as? [Any] { return .array(a.map(jsonValue)) }
    if let s = v as? String { return .string(s) }
    let data = (try? JSONSerialization.data(withJSONObject: v, options: .fragmentsAllowed)) ?? Data("null".utf8)
    return .raw(String(decoding: data, as: UTF8.self))
}

private struct Planner {
    var lib: Contents
    var plan = SyncPlan()
    var records: [(target: LibraryTarget, p: Placement)] = []
    var forgotten: Set<String> = []

    mutating func step(_ target: LibraryTarget?, _ kind: SyncStep.Kind, verb: String? = nil, rollback: Bool = false) {
        plan.add(AgentID(rawValue: target?.rawValue ?? "") ?? .claude, kind)
        plan.steps[plan.steps.count - 1].who = target?.rawValue ?? "library"
        plan.steps[plan.steps.count - 1].verb = verb
        plan.steps[plan.steps.count - 1].rollback = rollback
    }

    mutating func edit(_ target: LibraryTarget?, _ path: String, _ new: String, _ added: String, rollback: Bool = false) {
        do {
            let old = try fileText(path)
            if old != new {
                step(target, .edit(path: path, old: old, new: new, added: added), verb: old == nil ? "create " : "change ",
                     rollback: rollback)
            }
        } catch { plan.gap(nil, "\(path): \(reason(error))") }
    }

    mutating func place(_ p: Placement, _ target: LibraryTarget) {
        if let content = p.content { edit(target, p.dest, content, "rendered from \(p.source)") }
        else if p.copy { step(target, .copy(from: p.source, to: p.dest)) }
        else { step(target, .link(path: p.dest, to: p.source)) }
        records.append((target, p))
    }

    mutating func unplace(_ p: Placement, _ target: LibraryTarget) {
        if isLink(p.dest), let to = try? FileManager.default.destinationOfSymbolicLink(atPath: p.dest) {
            step(target, .unlink(path: p.dest, to: to))
        } else {
            step(target, .trash(path: p.dest))
        }
        forgotten.insert(p.dest)
    }

    /// Makes the homes match the list, for `only` (everything when nil) in `targets`.
    mutating func homes(_ targets: [LibraryTarget], only: Set<LibraryID>?, roots: AgentRoots) {
        for target in targets where lib.enabled(target) {
            let spec = TargetSpec(target, roots)
            for kind in [LibraryKind.agent, .skill] where spec.selective.contains(kind) { selective(kind, spec, only) }
            mcp(spec, only)
            if only == nil { surfaces(spec) }
        }
    }

    private mutating func selective(_ kind: LibraryKind, _ spec: TargetSpec, _ only: Set<LibraryID>?) {
        let mine = lib.assets.filter { $0.id.kind == kind && (only?.contains($0.id) ?? true) }
        if mine.isEmpty { return }
        let folder = spec.home + "/" + kind.plural
        if isLink(folder) && lib.inside(folder) {
            let rendered = kind == .agent && spec.render != nil
            let real = resolve(folder)
            let off = mine.filter {
                !lib.wanted($0.id, spec) && (only != nil || lib.listed($0.id))
                    && entryPath($0.path) == real + "/" + ($0.path as NSString).lastPathComponent
            }
            guard !off.isEmpty || (rendered && mine.contains(where: { lib.wanted($0.id, spec) })),
                  let to = try? FileManager.default.destinationOfSymbolicLink(atPath: folder) else { return }
            // The one link becomes a real folder of per-item links; the shared folder stays as it is.
            let first = plan.steps.count
            step(spec.target, .unlink(path: folder, to: to))
            var placed: Set<String> = []
            for asset in lib.assets where asset.id.kind == kind && lib.wanted(asset.id, spec) && exists(asset.path) {
                let p = lib.placement(asset, spec)
                place(p, spec.target)
                placed.insert(p.dest)
            }
            // Whatever else the agent saw there stays, listed or not.
            let gone = Set(off.map { ($0.path as NSString).lastPathComponent })
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: real)) ?? []).sorted()
            where name != ".DS_Store" && !gone.contains(name) && !placed.contains(folder + "/" + name) {
                step(spec.target, .link(path: folder + "/" + name, to: real + "/" + name))
            }
            // A failure part way must leave the folder link, not half a folder.
            for i in first..<plan.steps.count { plan.steps[i].rollback = true }
            return
        }
        for asset in mine {
            let p = lib.placement(asset, spec), want = lib.wanted(asset.id, spec)
            switch (want, lib.inspect(p)) {
            case (true, .absent):
                if exists(asset.path) { place(p, spec.target) }
                else { plan.gap(nil, "\(asset.id.name): the source \(asset.path) is missing.") }
            case (true, .stale):
                if p.content == nil { unplace(p, spec.target) }
                place(p, spec.target)
            case (false, .ok), (false, .stale):
                // A full sync leaves alone what the list never named and Bratty never put there.
                if only != nil || lib.listed(asset.id) || lib.deployments.contains(where: { $0["path"] as? String == p.dest }) {
                    unplace(p, spec.target)
                }
            case (true, .foreign): plan.gap(nil, "\(spec.target.rawValue): \(p.dest) was changed by hand and is left as it is.")
            case (false, .foreign) where only != nil:
                plan.gap(nil, "\(spec.target.rawValue): \(p.dest) was changed by hand and is left as it is.")
            default: break
            }
        }
    }

    private mutating func mcp(_ spec: TargetSpec, _ only: Set<LibraryID>?) {
        for file in spec.mcpFiles { mcp(spec, only, file) }
    }

    private mutating func mcp(_ spec: TargetSpec, _ only: Set<LibraryID>?, _ file: String) {
        guard let key = spec.mcp?.key else { return }
        let mcp = (file: file, key: key)
        let names = lib.assets.filter { $0.id.kind == .mcp && (only?.contains($0.id) ?? true) }.map(\.id.name)
        // A server dropped from the source is still named by `only`.
        let gone = (only ?? []).filter { $0.kind == .mcp && lib.asset($0) == nil }.map(\.name)
        if names.isEmpty && gone.isEmpty { return }
        let who = spec.target.rawValue
        if lib.inside(mcp.file) {
            return plan.gap(nil, "\(who): \(mcp.file) leads into the library; it is not written.")
        }
        do {
            let old = try fileText(mcp.file)
            var changed: [String] = []
            var add: [String] = [], remove: [String] = []
            for name in names {
                let id = LibraryID(kind: .mcp, name: name)
                switch (lib.wanted(id, spec), lib.mcpFound(name, spec, file)) {
                case (true, .absent): add.append(name)
                case (false, .ok): remove.append(name)
                case (false, .foreign) where only != nil:
                    plan.gap(nil, "\(who): MCP server \(name) was changed by hand in \(mcp.file); it is left there.")
                default: break // add-only: an existing entry is never overwritten
                }
            }
            if add.isEmpty && remove.isEmpty { return }
            var new: String
            if spec.target == .codex {
                var lines = (old ?? "").components(separatedBy: "\n")
                for name in remove {
                    if var r = lib.codexRange(name, lines) {
                        if r.upperBound < lines.count, lines[r.upperBound].isEmpty { r = r.lowerBound..<(r.upperBound + 1) }
                        lines.removeSubrange(r)
                        changed.append("remove MCP server \(name)")
                    }
                }
                new = lines.joined(separator: "\n")
                for name in add {
                    if !new.isEmpty { new += new.hasSuffix("\n") ? "\n" : "\n\n" }
                    new += lib.codexBlock(name)
                    changed.append("add MCP server \(name)")
                }
                _ = try MiniTOML.read(new)
            } else {
                var json = try JSONSplice(old ?? "{}\n")
                for name in remove {
                    try json.remove([mcp.key], name)
                    changed.append("remove MCP server \(name)")
                }
                if !add.isEmpty, try json.raw([], mcp.key) == nil { try json.set([], mcp.key, .object([])) }
                for name in add {
                    try json.set([mcp.key], name, jsonValue(lib.entry(name, spec.target)))
                    changed.append("add MCP server \(name)")
                }
                new = try json.checked()
            }
            edit(spec.target, mcp.file, new, changed.joined(separator: "\n"))
        } catch {
            plan.gap(nil, "\(who): \(mcp.file) cannot be edited: \(reason(error))")
        }
    }

    /// Commands, rules, hooks, instructions and other whole-folder or single-file links.
    private mutating func surfaces(_ spec: TargetSpec) {
        var links: [String: String] = [:]
        if let dir = spec.commandsDir { links[dir] = lib.assetsDir + "/commands" }
        for l in spec.links { links[l.home] = lib.assetsDir + "/" + l.source }
        for l in lib.extraLinks(spec.target) { links[l.home] = lib.root + "/" + l.source }
        if let fan = spec.fanout {
            let dir = lib.assetsDir + "/" + fan.sourceDir
            for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(fan.suffix) {
                links[fan.homeDir + "/" + name] = dir + "/" + name
            }
        }
        for (home, source) in links.sorted(by: { $0.key < $1.key }) where exists(source) {
            let dest = spec.home + "/" + home
            let p = Placement(dest: dest, source: source, copy: lib.copies(spec.target), cls: "link", id: home)
            if exists(dest) && resolve(dest) == resolve(source) { continue }
            if !exists(dest) { place(p, spec.target) }
            else { plan.gap(nil, "\(spec.target.rawValue): \(dest) is not the library's; it is left as it is.") }
        }
    }

    /// Writes down what was deployed, in osprey's state.json format.
    mutating func saveState() {
        if records.isEmpty && forgotten.isEmpty { return }
        var all = lib.deployments.filter { d in
            !forgotten.contains(d["path"] as? String ?? "")
                && !records.contains { r in
                    d["target"] as? String == r.target.rawValue && d["cls"] as? String == r.p.cls && d["id"] as? String == r.p.id
                }
        }
        let now = Date().ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))
        for r in records {
            all.append(["target": r.target.rawValue, "cls": r.p.cls, "id": r.p.id, "path": r.p.dest, "mode": r.p.mode,
                        "hash": r.p.content.map { sha256($0) as Any } ?? NSNull(), "syncedAt": now])
        }
        let q = JSONSplice.quote
        let rows = all.map { d in
            "    {\n" + ["target", "cls", "id", "path", "mode", "hash", "syncedAt"]
                .map { "      \(q($0)): " + ((d[$0] as? String).map(q) ?? "null") }.joined(separator: ",\n") + "\n    }"
        }
        var text = "{\n  \"deployments\": [" + (rows.isEmpty ? "]" : "\n" + rows.joined(separator: ",\n") + "\n  ]")
        if let old = (try? fileText(lib.statePath)) ?? nil, let json = try? JSONSplice(old),
           let last = (try? json.raw([], "lastSync")) ?? nil {
            text += ",\n  \"lastSync\": " + last
        }
        edit(nil, lib.statePath, text + "\n}\n", "deployment records")
    }

    // MARK: The list

    /// Puts an item on the list, or takes it off, for `targets`; other agents keep what they have.
    mutating func list(_ ids: [LibraryID], on: Bool, targets: [LibraryTarget], roots: AgentRoots) throws -> String {
        var config = try JSONSplice(lib.configText)
        var registry = try JSONSplice(lib.registryText)
        var mcp = try lib.mcpText.map { try JSONSplice($0) }
        let before = lib
        let specs = LibraryTarget.allCases.map { TargetSpec($0, roots) }
        var allow: [LibraryTarget: [LibraryKind: [String]]] = [:]
        func list(_ spec: TargetSpec, _ kind: LibraryKind) -> [String] {
            allow[spec.target]?[kind] ?? before.allow(spec.target, kind)
                ?? before.entries(kind).compactMap { $0["id"] as? String }
        }
        var touched: [LibraryTarget: Set<LibraryKind>] = [:]
        for id in ids {
            guard let asset = before.asset(id) else {
                plan.gap(nil, "\(id.name) is not in the library.")
                continue
            }
            if id.kind == .command || id.kind == .hook {
                plan.gap(nil, "\(id.name): \(id.kind.plural) are linked as one folder and cannot be switched one by one.")
                continue
            }
            if id.kind == .mcp {
                var server = before.servers[id.name] ?? [:]
                var rules = server["targets"] as? [String: Any] ?? [:]
                var exclude = Set(rules["exclude"] as? [String] ?? [])
                let was = before.listed(id)
                for t in targets { if on { exclude.remove(t.rawValue) } else { exclude.insert(t.rawValue) } }
                if on && !was {
                    exclude = Set(LibraryTarget.allCases.filter { !targets.contains($0) }.map(\.rawValue))
                    if server["enabled"] != nil { try mcp?.set(["mcpServers", id.name], "enabled", .raw("true")) }
                }
                if exclude != Set(rules["exclude"] as? [String] ?? []) {
                    rules["exclude"] = exclude.sorted()
                    server["targets"] = rules
                    try mcp?.set(["mcpServers", id.name], "targets", jsonValue(rules))
                }
                continue
            }
            if on && !before.listed(id) {
                try registry.append([], id.kind.plural, .object([("id", .string(id.name)), ("source", .string(asset.source))]))
                // Agents not asked for must not get it by having no allowlist.
                for spec in specs where !targets.contains(spec.target) && before.supports(id.kind, spec) {
                    allow[spec.target, default: [:]][id.kind] = list(spec, id.kind)
                    touched[spec.target, default: []].insert(id.kind)
                }
            }
            for spec in specs where targets.contains(spec.target) && before.supports(id.kind, spec) {
                var names = list(spec, id.kind)
                if on, !names.contains(id.name), before.allow(spec.target, id.kind) != nil || allow[spec.target]?[id.kind] != nil {
                    names.append(id.name)
                } else if !on, names.contains(id.name) {
                    names.removeAll { $0 == id.name }
                } else { continue }
                allow[spec.target, default: [:]][id.kind] = names
                touched[spec.target, default: []].insert(id.kind)
            }
        }
        for (target, kinds) in touched.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            if try config.raw([], "targets") == nil { try config.set([], "targets", .object([])) }
            if try config.raw(["targets"], target.rawValue) == nil {
                try config.set(["targets"], target.rawValue, .object([("enabled", .raw("true"))]))
            }
            for kind in kinds.sorted(by: { $0.rawValue < $1.rawValue }) {
                try config.set(["targets", target.rawValue], kind.allowKey!, .array(allow[target]![kind]!.map { .string($0) }))
            }
        }
        lib.configText = try config.checked()
        lib.registryText = try registry.checked()
        lib.mcpText = try mcp?.checked()
        try lib.parse()
        let names = ids.map(\.name).joined(separator: ", ")
        return "turn \(on ? "on" : "off") \(names) for \(targets.map(\.rawValue).joined(separator: ", "))"
    }

    /// The three list files, one edit each.
    mutating func saveLists(_ what: String) {
        edit(nil, lib.registryPath, lib.registryText, what, rollback: true)
        edit(nil, lib.configPath, lib.configText, what, rollback: true)
        if let text = lib.mcpText { edit(nil, lib.mcpPath, text, what, rollback: true) }
    }
}

extension AgentLibrary {
    private func planning(_ body: (inout Planner) throws -> Void) -> SyncPlan {
        Pending.planning {
            do {
                var planner = Planner(lib: try Contents(root))
                try body(&planner)
                planner.saveState()
                return planner.plan
            } catch {
                var plan = SyncPlan()
                plan.gap(nil, reason(error))
                return plan
            }
        }
    }

    public static func create(at root: String, roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        if exists(root + "/library.json") || exists(root + "/osprey.json") {
            plan.gap(nil, "\(root) is a library already.")
            return plan
        }
        let found = LibraryTarget.allCases.filter { $0 != .grok && exists(TargetSpec($0, roots).home) }
        let targets = (found.isEmpty ? [.claude] : found)
            .map { "    \"\($0.rawValue)\": {\n      \"enabled\": true,\n      \"mode\": \"symlink\"\n    }" }
        let config = """
            {
              "assetsDir": "assets",
              "registryFile": "registry/active.json",
              "mcpSource": "assets/mcp/mcp.json",
              "mcpMerge": "add-only",
              "targets": {
            \(targets.joined(separator: ",\n"))
              }
            }

            """
        let files = [("library.json", config),
                     ("registry/active.json", "{\n  \"agents\": [],\n  \"skills\": [],\n  \"commands\": [],\n  \"hooks\": []\n}\n"),
                     ("assets/mcp/mcp.json", "{\n  \"mcpServers\": {}\n}\n")]
        for (name, text) in files where !exists(root + "/" + name) {
            plan.add(.claude, .edit(path: root + "/" + name, old: nil, new: text, added: "empty library"))
            plan.steps[plan.steps.count - 1].who = "library"
        }
        return plan
    }

    public func setActive(_ ids: [LibraryID], on: Bool, targets: [LibraryTarget], roots: AgentRoots) -> SyncPlan {
        setActive(Dictionary(targets.map { ($0, ids) }, uniquingKeysWith: { a, _ in a }), on: on, roots: roots)
    }

    /// Each agent with its own selection, in one plan.
    public func setActive(_ picks: [LibraryTarget: [LibraryID]], on: Bool, roots: AgentRoots) -> SyncPlan {
        planning { p in
            // An agent the list leaves out keeps what its home holds now, with this one change.
            for (target, ids) in picks where !p.lib.managed(target) {
                let spec = TargetSpec(target, roots)
                p.lib.homeOnly[target] = []
                let now = p.lib.assets.filter { spec.selective.contains($0.id.kind) && p.lib.inspect(p.lib.placement($0, spec)) == .ok }
                let kept = Set(now.map(\.id))
                p.lib.homeOnly[target] = on ? kept.union(ids) : kept.subtracting(ids)
            }
            let listed = picks.filter { p.lib.managed($0.key) }
            var groups: [[LibraryID]: [LibraryTarget]] = [:]
            for target in LibraryTarget.allCases { if let ids = listed[target] { groups[ids, default: []].append(target) } }
            var what: [String] = []
            for (ids, targets) in groups.sorted(by: { $0.value[0].rawValue < $1.value[0].rawValue }) {
                what.append(try p.list(ids, on: on, targets: targets, roots: roots))
            }
            p.saveLists(what.joined(separator: "\n"))
            // Only real, enabled targets are written.
            for target in LibraryTarget.allCases {
                if let ids = picks[target] { p.homes([target], only: Set(ids), roots: roots) }
            }
        }
    }

    /// What differs between the list and the homes.
    public func sync(targets: [LibraryTarget]? = nil, roots: AgentRoots) -> SyncPlan {
        planning { p in p.homes(targets ?? LibraryTarget.allCases, only: nil, roots: roots) }
    }

    /// An existing skill, agent or command moves into the library and is linked back.
    public func add(from path: String, kind: LibraryKind, targets: [LibraryTarget], roots: AgentRoots) -> SyncPlan {
        planning { p in
            let name = (path as NSString).lastPathComponent
            var isDir: ObjCBool = false
            let there = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            guard there, !isLink(path), plainName(name), kind != .mcp, kind != .hook,
                  isDir.boolValue == (kind == .skill) else {
                return p.plan.gap(nil, "\(path) cannot be added as a \(kind.rawValue).")
            }
            var id = name
            if kind != .skill { id = String(name.dropLast(name.hasSuffix(".agent.md") ? 9 : name.hasSuffix(".md") ? 3 : 0)) }
            let dest = p.lib.assetsDir + "/" + kind.plural + "/" + name
            guard !exists(dest), p.lib.asset(LibraryID(kind: kind, name: id)) == nil else {
                return p.plan.gap(nil, "\(id) is in the library already.")
            }
            if kind == .skill {
                p.step(nil, .copy(from: path, to: dest), rollback: true)
            } else {
                guard let text = try fileText(path) else { return }
                p.step(nil, .edit(path: dest, old: nil, new: text, added: "copy of \(path)"), rollback: true)
            }
            var registry = try JSONSplice(p.lib.registryText)
            let source = kind.plural + "/" + name
            try registry.append([], kind.plural, .object([("id", .string(id)), ("source", .string(source))]))
            var config = try JSONSplice(p.lib.configText)
            if let key = kind.allowKey {
                for t in LibraryTarget.allCases {
                    let has = p.lib.allow(t, kind) != nil
                    if targets.contains(t) && has {
                        try config.append(["targets", t.rawValue], key, .string(id))
                    } else if !targets.contains(t) && !has && p.lib.enabled(t) && TargetSpec(t, roots).selective.contains(kind) {
                        if try config.raw(["targets"], t.rawValue) == nil { continue }
                        let names = p.lib.entries(kind).compactMap { $0["id"] as? String }
                        try config.set(["targets", t.rawValue], key, .array(names.map { .string($0) }))
                    }
                }
            }
            p.edit(nil, p.lib.registryPath, try registry.checked(), "add \(id)", rollback: true)
            p.edit(nil, p.lib.configPath, try config.checked(), "add \(id)", rollback: true)
            // The original goes to the Trash; a link takes its place.
            p.step(nil, .trash(path: path))
            p.plan.steps[p.plan.steps.count - 1].copy = dest
            p.step(nil, .link(path: path, to: dest))
            for t in targets where p.lib.enabled(t) {
                let spec = TargetSpec(t, roots)
                guard spec.selective.contains(kind), !(kind == .agent && spec.render != nil) else { continue }
                let at = spec.home + "/" + kind.plural + "/" + name
                if entryPath(at) != entryPath(path) && !exists(at) {
                    p.place(Placement(dest: at, source: dest, cls: kind.plural, id: name), t)
                }
            }
        }
    }

    /// The source goes to the Trash, with its list entries and every link to it.
    public func delete(_ ids: [LibraryID], roots: AgentRoots) -> SyncPlan {
        planning { p in
            var registry = try JSONSplice(p.lib.registryText)
            var config = try JSONSplice(p.lib.configText)
            var mcp = try p.lib.mcpText.map { try JSONSplice($0) }
            var sources: [String] = []
            for id in ids {
                guard let asset = p.lib.asset(id) else {
                    p.plan.gap(nil, "\(id.name) is not in the library.")
                    continue
                }
                if id.kind == .mcp {
                    try mcp?.remove(["mcpServers"], id.name)
                    continue
                }
                let now = try JSONSerialization.jsonObject(with: Data(try registry.checked().utf8)) as? [String: Any]
                if let i = (now?[id.kind.plural] as? [[String: Any]])?.firstIndex(where: { $0["id"] as? String == id.name }) {
                    try registry.removeElement([.key(id.kind.plural)], i)
                }
                if let key = id.kind.allowKey {
                    for t in LibraryTarget.allCases {
                        if let i = p.lib.allow(t, id.kind)?.firstIndex(of: id.name) {
                            let left = p.lib.allow(t, id.kind)!.enumerated().filter { $0.offset != i }.map(\.element)
                                .filter { name in !ids.contains(LibraryID(kind: id.kind, name: name)) }
                            try config.set(["targets", t.rawValue], key, .array(left.map { .string($0) }))
                        }
                    }
                }
                sources.append(asset.path)
            }
            // MCP entries are removed while the definitions are still known.
            var off = p.lib
            off.mcpText = try mcp?.checked()
            for t in LibraryTarget.allCases where p.lib.enabled(t) {
                let spec = TargetSpec(t, roots)
                for id in ids {
                    guard let asset = p.lib.asset(id), id.kind == .agent || id.kind == .skill,
                          spec.selective.contains(id.kind) else { continue }
                    let at = p.lib.placement(asset, spec)
                    let folder = (at.dest as NSString).deletingLastPathComponent
                    if isLink(folder) && p.lib.inside(folder) { continue } // goes with the source
                    switch p.lib.inspect(at) {
                    case .ok, .stale: p.unplace(at, t)
                    case .foreign: p.plan.gap(nil, "\(t.rawValue): \(at.dest) was changed by hand and is left as it is.")
                    case .absent: break
                    }
                }
                p.removeServers(ids.filter { $0.kind == .mcp }.map(\.name), spec)
            }
            p.edit(nil, p.lib.registryPath, try registry.checked(), "delete from the library", rollback: true)
            p.edit(nil, p.lib.configPath, try config.checked(), "delete from the library", rollback: true)
            if let text = off.mcpText { p.edit(nil, p.lib.mcpPath, text, "delete from the library", rollback: true) }
            for path in sources where exists(path) { p.step(nil, .trash(path: path)) }
        }
    }
}

extension Planner {
    /// Removes these servers from one agent's file where they are still as the library renders them.
    mutating func removeServers(_ names: [String], _ spec: TargetSpec) {
        if names.isEmpty || spec.mcp == nil { return }
        let kept = lib
        // Planned against a list on which they are off.
        var config = lib
        do {
            var json = try JSONSplice(config.mcpText ?? "{}")
            for name in names where config.servers[name] != nil {
                try json.set(["mcpServers", name], "targets", .object([("exclude", .array([.string(spec.target.rawValue)]))]))
            }
            config.mcpText = try json.checked()
            try config.parse()
        } catch { return plan.gap(nil, reason(error)) }
        lib = config
        mcp(spec, Set(names.map { LibraryID(kind: .mcp, name: $0) }))
        lib = kept
    }
}
