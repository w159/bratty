import CryptoKit
import Foundation
import BrattyPrivateFile

// On, off and remove for any selection, and Bratty's own editor. What is switched off and has no
// flag of its own waits in the shelf: the record is written before the original goes.

public enum AgentChange: String, Sendable, CaseIterable { case enable, disable, remove }

/// An entry's raw command may hold a secret: printing or reflecting it must not show it.
extension HookEntry: CustomStringConvertible, CustomReflectable {
    public var description: String { "\(agent.rawValue) \(id): \(command)" }
    public var customMirror: Mirror {
        Mirror(self, children: ["agent": agent, "id": id, "matcher": matcher as Any, "command": command])
    }
}

/// One switched-off thing. `raw` is the text cut out of the file, secrets included: never shown.
struct ShelfRecord: Codable {
    var kind: String
    var name: String
    /// The file or entry it came from.
    var origin: String
    /// A moved entry: where it waits, and the link's own text when it is a link.
    var held: String?
    var link: String?
    /// A cut of a JSON file.
    var raw: String?
    var event: String?
    var matcher: String?
    var group: Int?
    var handler: Int?
    var wholeGroup: Bool?
    /// The bytes cut and where, good while the file is still what the cut left.
    var offset: Int?
    var cut: Data?
    var before: String?
    var after: String?
}

enum Shelf {
    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func records(_ agent: AgentID, _ roots: AgentRoots) -> [(path: String, record: ShelfRecord)] {
        let fm = FileManager.default
        let base = roots.shelf + "/" + agent.rawValue
        return (fm.enumerator(atPath: base)?.compactMap { $0 as? String } ?? []).sorted().compactMap { rel in
            // <kind>/<id>.json; deeper files belong to a held folder.
            guard rel.hasSuffix(".json"), rel.split(separator: "/").count == 2,
                  let data = fm.contents(atPath: base + "/" + rel),
                  let record = try? JSONDecoder().decode(ShelfRecord.self, from: data) else { return nil }
            return (base + "/" + rel, record)
        }
    }

    static func newRecord(_ agent: AgentID, _ kind: ItemKind, _ roots: AgentRoots) -> String {
        roots.shelf + "/\(agent.rawValue)/\(kind.rawValue)/\(UUID().uuidString).json"
    }
}

/// Line edits of codex's config.toml tables.
enum ShelfTOML {
    /// The dotted path of a `[table]` line; nil for any other line.
    private static func header(_ line: Substring) -> [String]? {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("["), let e = (try? MiniTOML.read(t + "\n__k = 1\n"))?.last, e.path.last == "__k" else { return nil }
        return Array(e.path.dropLast())
    }

    private static func lines(_ text: String) -> [Substring] {
        var out: [Substring] = []
        var from = text.unicodeScalars.startIndex
        let u = text.unicodeScalars
        for i in u.indices where u[i] == "\n" {
            out.append(Substring(u[from...i]))
            from = u.index(after: i)
        }
        if from < u.endIndex { out.append(Substring(u[from...])) }
        return out
    }

    /// The lines of the table and its sub-tables.
    private static func span(_ all: [Substring], _ path: [String]) throws -> [Int] {
        var inside = false
        var out: [Int] = []
        for (i, line) in all.enumerated() {
            if let h = header(line) { inside = h.starts(with: path) }
            if inside { out.append(i) }
        }
        guard !out.isEmpty else { throw Unreadable("\(path.joined(separator: ".")) has no table of its own") }
        return out
    }

    static func removeTable(_ path: [String], in text: String) throws -> String {
        var all = lines(text)
        do {
            for i in try span(all, path).reversed() { all.remove(at: i) }
        } catch {
            let own = keyLines(all, path)
            guard !own.isEmpty else { throw error }
            for line in own.reversed() { all.remove(at: line.index) }
        }
        let new = all.joined()
        _ = try MiniTOML.read(new)
        return new
    }

    /// Where a table without a header of its own is written: an inline table or dotted keys.
    private static func keyLines(_ all: [Substring], _ path: [String]) -> [(index: Int, table: [String], key: [String])] {
        var table: [String] = []
        var out: [(Int, [String], [String])] = []
        for (i, line) in all.enumerated() {
            if let h = header(line) { table = h; continue }
            guard let e = (try? MiniTOML.read(String(line)))?.first else { continue }
            let full = table + e.path
            if full.starts(with: path) { out.append((i, table, full)) }
        }
        return out
    }

    private static func setInline(_ values: [(String, String?)], path: [String], in all: inout [Substring]) throws {
        let own = keyLines(all, path)
        guard let first = own.first else { throw Unreadable("\(path.joined(separator: ".")) was not found") }
        let newline = all.contains { $0.unicodeScalars.contains("\r") } ? "\r\n" : "\n"
        var line = String(all[first.index]).trimmingCharacters(in: .newlines)
        if own.count == 1, line.wholeMatch(of: /[^=]*=\s*\{.*\}\s*(#.*)?/) != nil {
            for (key, value) in values {
                let old = try Regex("([{,]\\s*)\(key)\\s*=\\s*(\"(?:[^\"\\\\]|\\\\.)*\"|'[^']*'|\\[(?:[^\\]\"']|\"(?:[^\"\\\\]|\\\\.)*\"|'[^']*')*\\]|[^,}\\s]+)(\\s*,)?")
                if let m = line.firstMatch(of: old) {
                    let lead = String(m.output[1].substring ?? "")
                    let comma = String(m.output[3].substring ?? "")
                    line.replaceSubrange(m.range, with: value.map { lead + "\(key) = \($0)" + comma }
                                         ?? (comma.isEmpty && lead.hasPrefix(",") ? "" : lead))
                } else if let value, let end = line.lastIndex(of: "}") {
                    let empty = line[..<end].trimmingCharacters(in: .whitespaces).hasSuffix("{")
                    line.insert(contentsOf: (empty ? "" : ", ") + "\(key) = \(value) ", at: end)
                }
            }
            all[first.index] = Substring(line + newline)
            return
        }
        let prefix = path.dropFirst(first.table.count)
            .map { $0.wholeMatch(of: /[A-Za-z0-9_\-]+/) != nil ? $0 : JSONSplice.quote($0) }.joined(separator: ".")
        for (key, value) in values {
            let new = value.map { Substring("\(prefix).\(key) = \($0)\(newline)") }
            let now = keyLines(all, path)
            if let at = now.first(where: { $0.key == path + [key] }) {
                if let new { all[at.index] = new } else { all.remove(at: at.index) }
            } else if let new, let last = now.last {
                if !all[last.index].unicodeScalars.contains("\n") { all[last.index] += newline }
                all.insert(new, at: last.index + 1)
            }
        }
    }

    /// Replaces the given keys of one table; a nil value only removes the key.
    static func set(_ values: [(String, String?)], table path: [String], in text: String) throws -> String {
        var all = lines(text)
        guard let at = try? span(all, path), header(all[at[0]]) == path else {
            try setInline(values, path: path, in: &all)
            let new = all.joined()
            _ = try MiniTOML.read(new)
            return new
        }
        let head = at[0]
        let end = at.dropFirst().first { header(all[$0]) != nil } ?? (at.last! + 1)
        let newline = text.utf8.contains(13) ? "\r\n" : "\n"
        var body = Array(all[(head + 1)..<end])
        var added: [Substring] = []
        for (key, value) in values {
            var found = false
            var i = 0
            while i < body.count {
                guard body[i].drop(while: \.isWhitespace).wholeMatch(of: /([A-Za-z0-9_\-]+)\s*=[\s\S]*/)?.1 == key[...] else {
                    i += 1
                    continue
                }
                // A value over several lines ends where it reads as a whole one.
                var n = 1
                while i + n < body.count, (try? MiniTOML.read(body[i..<(i + n)].joined())) == nil { n += 1 }
                body.removeSubrange(i..<(i + n))
                if let value, !found { body.insert(Substring("\(key) = \(value)\(newline)"), at: i); i += 1 }
                found = true
            }
            if let value, !found { added.append(Substring("\(key) = \(value)\(newline)")) }
        }
        if !all[head].unicodeScalars.contains("\n") { all[head] += newline }
        all.replaceSubrange((head + 1)..<end, with: added + body)
        let new = all.joined()
        _ = try MiniTOML.read(new)
        return new
    }

    static func replaceServer(_ name: String, _ d: MCPDefinition, in text: String) throws -> String {
        let q = JSONSplice.quote
        return try set([("command", d.url == nil ? q(d.command[0]) : nil),
                        ("args", d.url == nil && d.command.count > 1
                         ? "[" + d.command.dropFirst().map(q).joined(separator: ", ") + "]" : nil),
                        ("url", d.url.map(q))],
                       table: ["mcp_servers", name], in: text)
    }
}

/// Folds every change of one file into one edit step.
private struct Batch {
    struct File { let agent: AgentID; let old: String?; var new: String; var shown: [String] }
    var files: [String: File] = [:]
    var order: [String] = []
    var keeps: [(AgentID, String, String, String)] = []

    mutating func change(_ path: String, _ agent: AgentID, shown: String,
                         _ body: (String) throws -> String) throws {
        let key = resolve(path)
        var file: File
        if let f = files[key] { file = f }
        else {
            let old = try fileText(path)
            file = File(agent: agent, old: old, new: old ?? "{}\n", shown: [])
        }
        file.new = try body(file.new)
        file.shown.append(shown)
        if files[key] == nil { order.append(key) }
        files[key] = file
    }
}

extension ManagePlanner {
    public static func can(_ change: AgentChange, _ item: AgentItem) -> Bool {
        if item.kind == .settings { return false }
        if change == .remove, item.kind == .plugin, item.name.hasSuffix("@builtin") { return false }
        // codex's [hooks] tables in config.toml are not handlers Bratty can cut out.
        if item.kind == .hook, item.hook == nil, item.shelf == nil, !item.path.hasSuffix(".ts") { return false }
        switch change {
        case .enable: return item.enabled == false
        case .disable: return item.enabled == true
        case .remove: return true
        }
    }

    public static func change(_ change: AgentChange, items: [AgentItem], roots: AgentRoots,
                              environment: [String: String]) -> SyncPlan {
        Pending.planning { draft(change, items: items, roots: roots, environment: environment) }
    }

    private static func draft(_ change: AgentChange, items: [AgentItem], roots: AgentRoots,
                              environment: [String: String]) -> SyncPlan {
        var plan = SyncPlan()
        var batch = Batch()
        var moves: [(AgentID, SyncStep.Kind, String)] = []
        var commands: [(AgentID, [String])] = []
        var forgets: [(AgentID, String)] = []
        var library: [AgentID: [LibraryID]] = [:]
        var hooks: [AgentItem] = []
        var restores: [(AgentID, String, ShelfRecord)] = []
        // One folder can serve several agents (~/.agents/skills): it moves once.
        var entries = Set<String>()
        let owner = items.contains { $0.libraryID != nil } ? AgentLibrary.locate(roots: roots) : nil
        let owned = owner.flatMap { try? Contents($0.root) }

        for item in items where can(change, item) {
            let agent = item.agent
            // An entry the library did not place (another folder, another name) is a link like any other.
            if let id = item.libraryID, let owner, let owned, item.shelf == nil,
               owner.controls(id, agent, entry: item.kind == .skill ? (item.path as NSString).deletingLastPathComponent : item.path, roots, owned) {
                library[agent, default: []].append(id)
                continue
            }
            do {
                if let path = item.shelf {
                    guard let record = Shelf.records(agent, roots).first(where: { $0.path == path })?.record else {
                        throw Unreadable("it is no longer in the shelf")
                    }
                    if change == .remove {
                        if let held = record.held, exists(held) { moves.append((agent, .trash(path: held), held)) }
                        forgets.append((agent, path))
                    } else if let held = record.held {
                        guard !exists(record.origin) else { throw Unreadable("something is at \(record.origin) now") }
                        moves.append((agent, .move(from: held, to: record.origin, link: record.link), record.origin))
                        forgets.append((agent, path))
                    } else {
                        restores.append((agent, path, record))
                    }
                } else if item.kind == .hook, item.hook != nil {
                    hooks.append(item)
                } else if item.kind == .skill || item.kind == .agent || item.kind == .hook
                            || (item.kind == .plugin && isExtension(item)) {
                    let entry = item.kind == .skill ? (item.path as NSString).deletingLastPathComponent : item.path
                    guard exists(entry) else { throw Unreadable("it was not found") }
                    guard entries.insert(entry).inserted else { continue }
                    if change == .remove {
                        moves.append((agent, .trash(path: entry), entry))
                    } else {
                        let record = Shelf.newRecord(agent, item.kind, roots)
                        let held = (record as NSString).deletingPathExtension + "/" + (entry as NSString).lastPathComponent
                        let link = try? FileManager.default.destinationOfSymbolicLink(atPath: entry)
                        try keep(ShelfRecord(kind: item.kind.rawValue, name: item.name, origin: entry, held: held, link: link),
                                 at: record, agent, &batch.keeps)
                        // A relative link would dangle from the shelf.
                        moves.append((agent, .move(from: entry, to: held, link: link.map { _ in resolve(entry) }), entry))
                    }
                } else if item.kind == .mcp {
                    try server(change, item, roots, &batch)
                } else if item.kind == .plugin {
                    try package(change, item, roots, &batch, &commands, environment)
                }
            } catch {
                plan.gap(agent, "\(item.name): \(reason(error)).")
            }
        }

        // Highest first, so the positions of the ones still to go hold.
        hooks.sort { a, b in
            (a.path, a.hook!.event, a.hook!.group, a.hook!.handler) > (b.path, b.hook!.event, b.hook!.group, b.hook!.handler)
        }
        for item in hooks {
            do { try cutHook(change, item, roots, &batch) }
            catch { plan.gap(item.agent, "\(item.name): \(reason(error)).") }
        }
        // The last cut first, so each finds the file as it left it.
        var pending = restores
        while !pending.isEmpty {
            let next = pending.firstIndex { r in
                let now = batch.files[resolve(r.2.origin)]?.new ?? ((try? fileText(r.2.origin)) ?? nil) ?? ""
                return r.2.after == Shelf.hash(now)
            } ?? 0
            let (agent, path, record) = pending.remove(at: next)
            do {
                try batch.change(record.origin, agent, shown: "\(record.name): on again") { try restore(record, into: $0) }
                forgets.append((agent, path))
            } catch {
                plan.gap(agent, "\(record.name): \(reason(error)).")
            }
        }

        // Records first: whatever stops the run, nothing is lost.
        for (agent, path, text, what) in batch.keeps { plan.add(agent, .keep(path: path, text: text, what: what)) }
        for key in batch.order {
            let f = batch.files[key]!
            guard f.new != f.old else { continue }
            edit(&plan, f.agent, roots, key, f.old, f.new, f.shown.joined(separator: "\n"), verb: "change ")
        }
        for (agent, kind, path) in moves {
            plan.add(agent, kind)
            placeRemoval(&plan, path, agent, roots)
        }
        for (agent, argv) in commands { plan.add(agent, .command(argv)) }
        for (agent, path) in forgets { plan.add(agent, .forget(path: path)) }

        if !library.isEmpty {
            if let lib = AgentLibrary.locate(roots: roots) {
                var picks: [LibraryTarget: [LibraryID]] = [:]
                for (agent, ids) in library {
                    if let target = LibraryTarget(rawValue: agent.rawValue) {
                        picks[target] = ids.sorted { ($0.kind.rawValue, $0.name) < ($1.kind.rawValue, $1.name) }
                    }
                }
                plan.merge(lib.setActive(picks, on: change == .enable, roots: roots))
            } else {
                plan.gap(nil, "The library was not found.")
            }
        }
        return plan
    }

    private static func isExtension(_ item: AgentItem) -> Bool {
        (item.agent == .omp || item.agent == .pi) && item.path.contains("/agent/extensions/")
    }

    private static func keep(_ record: ShelfRecord, at path: String, _ agent: AgentID, _ keeps: inout [(AgentID, String, String, String)]) throws {
        let text = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        keeps.append((agent, path, text, "\(record.kind) \(record.name)"))
    }

    /// Cuts from the file, and notes the exact bytes so putting back gives the same file.
    private static func cut(_ record: inout ShelfRecord, from text: String, _ body: (inout JSONSplice) throws -> Void) throws -> String {
        var doc = try JSONSplice(text)
        try body(&doc)
        let new = try doc.checked()
        let a = Array(text.utf8), b = Array(new.utf8)
        var at = 0
        while at < b.count, a[at] == b[at] { at += 1 }
        record.offset = at
        record.cut = Data(a[at..<(at + a.count - b.count)])
        record.before = Shelf.hash(text)
        record.after = Shelf.hash(new)
        return new
    }

    private static func restore(_ r: ShelfRecord, into text: String) throws -> String {
        if r.after == Shelf.hash(text), let at = r.offset, let cut = r.cut {
            var b = Array(text.utf8)
            b.insert(contentsOf: cut, at: at)
            return String(decoding: b, as: UTF8.self)
        }
        guard let raw = r.raw else { throw Unreadable("its record is incomplete") }
        var doc = try JSONSplice(text)
        func ensure(_ path: [String], _ key: String, _ empty: JSONSplice.Value) throws {
            if try doc.raw(path, key) == nil { try doc.set(path, key, empty) }
        }
        if r.kind == ItemKind.mcp.rawValue {
            try ensure([], "mcpServers", .object([]))
            guard try doc.raw(["mcpServers"], r.name) == nil else { throw Unreadable("a server of that name is there now") }
            try doc.set(["mcpServers"], r.name, .raw(raw))
        } else if r.kind == ItemKind.plugin.rawValue {
            try ensure([], "packages", .array([]))
            try doc.append([], "packages", .raw(raw))
        } else if let event = r.event {
            try ensure([], "hooks", .object([]))
            try ensure(["hooks"], event, .array([]))
            let groups = (try? JSONSerialization.jsonObject(with: Data(try doc.text(at: [.key("hooks"), .key(event)]).utf8)))
                as? [[String: Any]] ?? []
            let same = groups.indices.filter { groups[$0]["matcher"] as? String == r.matcher }
            // Already back (put there by hand, or never taken out): a second copy would run twice.
            let there = same.flatMap { groups[$0]["hooks"] as? [NSDictionary] ?? [] }
            let held = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? NSDictionary
            let mine = r.wholeGroup == true ? held?["hooks"] as? [NSDictionary] ?? [] : held.map { [$0] } ?? []
            if !mine.isEmpty && mine.allSatisfy(there.contains) { return text }
            if r.wholeGroup != true, let g = same.first(where: { $0 == r.group }) ?? same.first {
                var handlers = try (0..<doc.count([.key("hooks"), .key(event), .index(g), .key("hooks")])).map {
                    JSONSplice.Value.raw(try doc.text(at: [.key("hooks"), .key(event), .index(g), .key("hooks"), .index($0)]))
                }
                handlers.insert(.raw(raw), at: min(r.handler ?? handlers.count, handlers.count))
                var fields: [(String, JSONSplice.Value)] = []
                if let m = r.matcher { fields.append(("matcher", .string(m))) }
                fields.append(("hooks", .array(handlers)))
                var all = try groups.indices.map {
                    JSONSplice.Value.raw(try doc.text(at: [.key("hooks"), .key(event), .index($0)]))
                }
                all[g] = .object(fields)
                try doc.set(["hooks"], event, .array(all))
            } else {
                var group: [(String, JSONSplice.Value)] = []
                if let m = r.matcher { group.append(("matcher", .string(m))) }
                group.append(("hooks", .array([.raw(raw)])))
                try doc.append(["hooks"], event, r.wholeGroup == true ? .raw(raw) : .object(group))
            }
        }
        return try doc.checked()
    }

    private static func cutHook(_ change: AgentChange, _ item: AgentItem, _ roots: AgentRoots,
                                _ batch: inout Batch) throws {
        let e = item.hook!
        let shown = "\(e.event) hook \(change == .remove ? "removed" : "off"): \(e.command)"
        var keeps: [(AgentID, String, String, String)] = []
        defer { batch.keeps += keeps }
        try batch.change(item.path, item.agent, shown: shown) { text in
            let current = hooks(in: text, agent: item.agent)
            guard current.contains(where: { $0.id == e.id && $0.raw == e.raw && $0.matcher == e.matcher }) else {
                throw Unreadable("that hook changed; refresh and try again")
            }
            let list: [JSONSplice.Step] = [.key("hooks"), .key(e.event), .index(e.group), .key("hooks")]
            let doc = try JSONSplice(text)
            let alone = try doc.count(list) == 1
            var record = ShelfRecord(kind: item.kind.rawValue, name: item.name, origin: item.path)
            record.event = e.event
            record.matcher = e.matcher
            record.group = e.group
            record.handler = e.handler
            record.wholeGroup = alone
            record.raw = try doc.text(at: alone ? [.key("hooks"), .key(e.event), .index(e.group)] : list + [.index(e.handler)])
            let new = try cut(&record, from: text) { doc in
                if !alone { return try doc.removeElement(list, e.handler) }
                let event: [JSONSplice.Step] = [.key("hooks"), .key(e.event)]
                if try doc.count(event) == 1 { try doc.remove(["hooks"], e.event) }
                else { try doc.removeElement(event, e.group) }
            }
            if change == .disable { try keep(record, at: Shelf.newRecord(item.agent, .hook, roots), item.agent, &keeps) }
            return new
        }
    }

    private static func server(_ change: AgentChange, _ item: AgentItem, _ roots: AgentRoots, _ batch: inout Batch) throws {
        let shown = "MCP server \(item.name): \(change == .remove ? "removed" : change == .enable ? "on" : "off")"
        var keeps: [(AgentID, String, String, String)] = []
        defer { batch.keeps += keeps }
        try batch.change(item.path, item.agent, shown: shown) { text in
            if item.agent == .codex {
                if change == .remove { return try ShelfTOML.removeTable(["mcp_servers", item.name], in: text) }
                return try ShelfTOML.set([("enabled", "\(change == .enable)")], table: ["mcp_servers", item.name], in: text)
            }
            var doc = try JSONSplice(text)
            guard try doc.raw(["mcpServers"], item.name) != nil else { throw Unreadable("it was not found") }
            if change == .enable {
                // Off by the file's own flags, not by the shelf.
                try doc.set(["mcpServers", item.name], "enabled", .raw("true"))
                if let list = try doc.raw([], "disabledServers"),
                   let names = (try? JSONSerialization.jsonObject(with: Data(list.utf8))) as? [String],
                   let i = names.firstIndex(of: item.name) {
                    try doc.removeElement([.key("disabledServers")], i)
                }
                return try doc.checked()
            }
            var record = ShelfRecord(kind: item.kind.rawValue, name: item.name, origin: item.path)
            record.raw = try doc.raw(["mcpServers"], item.name)
            let new = try cut(&record, from: text) { try $0.remove(["mcpServers"], item.name) }
            if change == .disable { try keep(record, at: Shelf.newRecord(item.agent, .mcp, roots), item.agent, &keeps) }
            return new
        }
    }

    private static func package(_ change: AgentChange, _ item: AgentItem, _ roots: AgentRoots, _ batch: inout Batch,
                                _ commands: inout [(AgentID, [String])], _ environment: [String: String]) throws {
        let agent = item.agent
        if change == .remove {
            if agent == .pi, AgentRunner.find("pi", environment) == nil { throw Unreadable("pi is not installed") }
            commands.append((agent, try AgentCommand.argv(.uninstallPlugin(name: item.name), agent: agent)))
            return
        }
        // omp keeps the state of a marketplace plugin itself.
        if agent == .omp, item.path.hasSuffix("/installed_plugins.json") {
            commands.append((agent, try AgentCommand.argv(.setPlugin(name: item.name, enabled: change == .enable), agent: agent)))
            return
        }
        let on = JSONSplice.Value.raw("\(change == .enable)")
        let shown = "plugin \(item.name): \(change == .enable ? "on" : "off")"
        let file = agent == .omp ? roots.home + "/.omp/plugins/omp-plugins.lock.json" : item.path
        var keeps: [(AgentID, String, String, String)] = []
        defer { batch.keeps += keeps }
        try batch.change(file, agent, shown: shown) { text in
            if agent == .codex {
                return try ShelfTOML.set([("enabled", "\(change == .enable)")], table: ["plugins", item.name], in: text)
            }
            var doc = try JSONSplice(text)
            switch agent {
            case .claude:
                if try doc.raw([], "enabledPlugins") == nil { try doc.set([], "enabledPlugins", .object([])) }
                try doc.set(["enabledPlugins"], item.name, on)
            case .omp:
                if try doc.raw([], "plugins") == nil { try doc.set([], "plugins", .object([])) }
                if try doc.raw(["plugins"], item.name) == nil { try doc.set(["plugins"], item.name, .object([])) }
                try doc.set(["plugins", item.name], "enabled", on)
            default:
                let list = try doc.text(at: [.key("packages")])
                let all = (try JSONSerialization.jsonObject(with: Data(list.utf8))) as? [Any] ?? []
                guard let i = all.firstIndex(where: {
                    (($0 as? String) ?? ($0 as? [String: Any])?["source"] as? String).map(AgentSecrets.mask) == item.name
                }) else { throw Unreadable("it was not found") }
                var record = ShelfRecord(kind: item.kind.rawValue, name: item.name, origin: item.path)
                record.raw = try doc.text(at: [.key("packages"), .index(i)])
                let new = try cut(&record, from: text) { try $0.removeElement([.key("packages")], i) }
                try keep(record, at: Shelf.newRecord(agent, .plugin, roots), agent, &keeps)
                return new
            }
            return try doc.checked()
        }
    }

    // MARK: Editor

    public static func fileContents(_ path: String) throws -> String {
        guard let text = try fileText(path) else { throw Unreadable("\(path) does not exist") }
        return text
    }

    /// `old`: what the editor read, nil for a new file.
    public static func saveFile(_ path: String, old: String?, new: String, agent: AgentID, roots: AgentRoots) -> SyncPlan {
        var plan = SyncPlan()
        let name = (path as NSString).lastPathComponent
        do {
            if path.hasSuffix(".json") {
                _ = try JSONSerialization.jsonObject(with: Data(new.utf8), options: .fragmentsAllowed)
            } else if path.hasSuffix(".toml") {
                _ = try MiniTOML.read(new)
            }
        } catch {
            let why = (error as? Unreadable)?.message ?? (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
                ?? error.localizedDescription
            plan.gap(agent, "\(name) is not saved: \(why)")
            return plan
        }
        guard new != old else {
            plan.gap(agent, "nothing to change.")
            return plan
        }
        edit(&plan, agent, roots, path, old, new, "the edited text of \(name)", verb: old == nil ? "create " : "save ")
        if let lib = AgentLibrary.locate(roots: roots), let id = lib.owner(of: path) {
            let users = lib.items(roots: roots).first { $0.id == id }?.states
                .filter { $0.value == .on || $0.value == .changed }.map(\.key.rawValue).sorted() ?? []
            if !users.isEmpty { plan.gap(nil, "\(name) is shared by \(users.joined(separator: ", ")).") }
        }
        return plan
    }
}
