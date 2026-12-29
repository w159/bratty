import BrattyAgents
import Foundation
import Observation

/// One flag for every change to agent files: while one runs, no other starts.
@MainActor
@Observable
final class AgentActivity {
    static let shared = AgentActivity()
    var running = false
}

enum SetupTab: String, CaseIterable, Identifiable {
    case library, skill, agent, hook, mcp, plugin, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .library: "Library"
        case .skill: "Skills"
        case .agent: "Agents"
        case .hook: "Hooks"
        case .mcp: "MCP Servers"
        case .plugin: "Plugins"
        case .settings: "Settings"
        }
    }
    var itemKind: ItemKind? { ItemKind(rawValue: rawValue) }
}

enum SetupStateFilter: CaseIterable {
    case all, on, off, linked, different, missing

    static func choices(_ tab: SetupTab) -> [SetupStateFilter] {
        tab == .library ? [.all, .on, .off, .different, .missing] : [.all, .on, .off, .linked, .different]
    }
    func title(_ tab: SetupTab) -> String {
        let library = tab == .library
        return switch self {
        case .all: "All"
        case .on: library ? "On anywhere" : "On"
        case .off: library ? "Off everywhere" : "Off"
        case .linked: "Linked"
        case .different: library ? "Different from the list" : "Different"
        case .missing: "Missing source"
        }
    }
}

enum SetupMark: Equatable {
    case on, off, missing, differs, changed, extra
    /// The agent loads it from another agent's folder.
    case borrowed
    /// Not there, and it cannot be put there; the row says why.
    case blocked

    var isOn: Bool { ![.off, .missing, .blocked].contains(self) }
}

/// One thing, in every agent that has it.
struct SetupRow: Identifiable, Sendable {
    let id: String
    let name: String
    var detail = ""
    var items: [AgentItem] = []
    var library: LibraryItem?
    /// Agents whose version is not the common one.
    var differs: Set<AgentID> = []
    /// The folder of another agent that an agent loads this from.
    var borrowed: [AgentID: String] = [:]
    /// Why a cell cannot be filled, or cannot be emptied.
    var blocked: [AgentID: String] = [:]
    /// Listed in the library, but its source is gone.
    var missingSource = false
    /// Agent or library target name to its mark. Set once by `settle`, so lists never rebuild it.
    private(set) var marks: [String: SetupMark] = [:]
    private(set) var searchText = ""

    var isBratty: Bool { items.contains { $0.hook?.isBratty == true } }
    var linked: Bool { items.contains(where: \.isSymlink) }
    /// Library folders that are linked whole cannot be switched one by one.
    var isFolder: Bool { library.map { $0.id.kind == .command || $0.id.kind == .hook } ?? false }
    func items(_ agent: AgentID) -> [AgentItem] { items.filter { $0.agent == agent } }

    mutating func settle() {
        searchText = (name + "\n" + detail).lowercased()
        marks = readMarks()
    }

    private func readMarks() -> [String: SetupMark] {
        var out: [String: SetupMark] = [:]
        if let library {
            for (target, state) in library.states {
                switch state {
                case .on: out[target.rawValue] = .on
                case .off: out[target.rawValue] = .off
                case .missing: out[target.rawValue] = .missing
                case .extra: out[target.rawValue] = .extra
                case .changed: out[target.rawValue] = .changed
                case .unsupported: break
                }
            }
            return out
        }
        for item in items {
            let mark: SetupMark = item.enabled == false ? .off : differs.contains(item.agent) ? .differs : .on
            if out[item.agent.rawValue] != .on { out[item.agent.rawValue] = mark }
        }
        for agent in borrowed.keys { out[agent.rawValue] = .borrowed }
        for agent in blocked.keys where out[agent.rawValue] == nil { out[agent.rawValue] = .blocked }
        return out
    }
    var isOn: Bool { marks.values.contains(where: \.isOn) }
    /// What the tooltip and a click on a cell say when nothing can be done there.
    func reason(_ agent: AgentID) -> String? {
        if let dir = borrowed[agent] { return "\(agent.rawValue) reads it from \(DashPath.show(dir)). Change it there." }
        return blocked[agent]
    }
    /// On for some agents and off for others.
    var isMixed: Bool { isOn && marks.values.contains { $0 == .off || library != nil && $0 == .missing } }
}

/// One readable line of the confirm sheet: what happens to what.
struct SetupEffect: Identifiable {
    let id = UUID()
    let kind: ItemKind?
    let name: String
    let agent: String
    let what: String
}

/// The offer to copy a shared library into Bratty's own folder.
struct SetupMove: Sendable {
    let from: String, to: String
    let plan: SyncPlan
    let items: Int
    /// Links to repoint, per agent.
    let counts: [(String, Int)]
    var links: Int { counts.reduce(0) { $0 + $1.1 } }
    var text: String {
        "Copies \(items) skills, agents and files into \(to) and points \(links) links at the copy. "
            + "\(from) is left untouched."
    }

    init(from library: AgentLibrary, roots: AgentRoots) {
        from = library.root
        to = AgentLibrary.defaultRoot(roots)
        plan = AgentLibrary.move(from: from, to: to, roots: roots)
        items = library.items(roots: roots).filter { $0.id.kind != .mcp }.count
        var found: [String: Int] = [:]
        for step in plan.steps {
            // The summary starts with who the step is for.
            if case .relink = step.kind { found[String(step.summary.prefix { $0 != ":" }), default: 0] += 1 }
        }
        counts = found.sorted { $0.key < $1.key }
    }
}

/// What the one confirm sheet lists.
struct SetupPending: Identifiable {
    let id = UUID()
    var title: String
    var confirm: String
    var plans: [SyncPlan]
    var notes: [String] = []
    /// Makes the plans anew at the moment of applying: a running agent rewrites its files all the time.
    var again: (() -> [SyncPlan])?
    var effects: [SetupEffect] = []
    var destructive = false
    /// The second choice for a library item: "Remove from all agents".
    var alternate: (label: String, plans: [SyncPlan])?
    var chooseAfter: String?

    var lines: [String] { plans.flatMap { $0.steps.map(\.summary) } }
    var gaps: [String] { plans.flatMap(\.gaps) }
    var canApply: Bool { plans.contains { !$0.steps.isEmpty } }
}

struct SetupSetting: Identifiable, Sendable {
    let agent: AgentID
    let key: String
    let value: String
    let file: String
    /// The file Bratty writes single keys into; other files are edited whole.
    let editable: Bool
    var id: String { agent.rawValue + "|" + file + "|" + key }
}

struct SetupSnapshot: Sendable {
    var rows: [SetupTab: [SetupRow]] = [:]
    var settings: [SetupSetting] = []
    var settingsFiles: [AgentID: String] = [:]
    var issues: [AgentIssue] = []
    var library: AgentLibrary?
    /// The library targets that some item can be deployed to.
    var targets: [String] = []
    var differences: [LibraryTarget: Int] = [:]
    var problems: [LibraryProblem] = []
    var missingSources: [LibraryID] = []
    var move: SetupMove?

    static func read(_ roots: AgentRoots, environment: [String: String] = ProcessInfo.processInfo.environment) -> SetupSnapshot {
        var out = SetupSnapshot()
        var inventories: [AgentID: AgentInventory] = [:]
        var groups: [SetupTab: [String: SetupRow]] = [:]
        for agent in AgentID.allCases {
            let inventory = AgentScanner.scan(agent, roots: roots)
            inventories[agent] = inventory
            out.issues += inventory.issues
            out.settingsFiles[agent] = ManagePlanner.settingsFile(agent, roots)
            for item in inventory.items {
                if item.kind == .settings {
                    out.settings += values(item, main: out.settingsFiles[agent] ?? "")
                    continue
                }
                guard let tab = SetupTab(rawValue: item.kind.rawValue) else { continue }
                var key = item.name, name = item.name, detail = item.detail
                if let h = item.hook {
                    key = h.identity
                    name = h.event + (h.matcher.map { " [\($0)]" } ?? "")
                    detail = AgentSecrets.mask(h.command)
                }
                var row = groups[tab, default: [:]][key] ?? SetupRow(id: tab.rawValue + "|" + key, name: name)
                if row.detail.isEmpty { row.detail = detail }
                row.items.append(item)
                groups[tab, default: [:]][key] = row
            }
        }
        for other in AgentOverview.read(roots: roots).rows where other.hasDifference {
            guard let tab = SetupTab(rawValue: other.kind.rawValue), tab != .hook,
                  var row = groups[tab]?[other.name] else { continue }
            row.differs = Set(other.cells.filter { $0.value == .differs }.map(\.key))
            groups[tab]?[other.name] = row
        }
        let adder = SetupAdder(roots: roots, environment: environment, inventories: inventories)
        for (tab, found) in groups {
            groups[tab] = found.mapValues { adder.checked($0) }
        }
        for (tab, found) in groups {
            out.rows[tab] = found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        let own = AgentLibrary.locate(roots: roots)
        // ponytail: planned on every read until the move is done; cache it if the reads get slow.
        if let from = own.map({ $0.isShared ? $0 : nil }) ?? AgentLibrary.found(roots: roots) {
            out.move = SetupMove(from: from, roots: roots)
        }
        if let library = own {
            out.library = library
            out.rows[.library] = library.items(roots: roots).map {
                SetupRow(id: "library|\($0.id.kind.rawValue)|\($0.id.name)", name: $0.id.name,
                         detail: $0.detail, library: $0)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            out.missingSources = (out.rows[.library] ?? []).compactMap(\.library)
                .filter { $0.id.kind != .mcp && !FileManager.default.fileExists(atPath: $0.source) }.map(\.id)
            for target in LibraryTarget.allCases {
                let n = library.sync(targets: [target], roots: roots).steps.count
                if n > 0 { out.differences[target] = n }
            }
            // Missing sources have their own one-button fix.
            out.problems = library.problems(roots: roots).filter { !$0.message.hasSuffix("the source is missing") }
        }
        let gone = Set(out.missingSources)
        for (tab, rows) in out.rows {
            out.rows[tab] = rows.map { row in
                var row = row
                row.missingSource = row.library.map { gone.contains($0.id) } ?? false
                row.settle()
                return row
            }
        }
        let used = Set((out.rows[.library] ?? []).flatMap { $0.marks.keys })
        out.targets = LibraryTarget.allCases.map(\.rawValue).filter(used.contains)
        // The library reads by kind; within a kind the names stay in order.
        if let library = out.rows[.library] {
            out.rows[.library] = LibraryKind.allCases.flatMap { kind in library.filter { $0.library?.id.kind == kind } }
        }
        return out
    }

    private static func values(_ item: AgentItem, main: String) -> [SetupSetting] {
        let text = (try? ManagePlanner.fileContents(item.path)) ?? ""
        var found: [String: String] = [:]
        if item.path.hasSuffix(".toml") {
            for line in text.split(separator: "\n") {
                if line.hasPrefix("[") { break }
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2 { found[parts[0]] = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            }
        } else if item.path.hasSuffix(".yml") {
            // Top-level `key: value` lines; a key with a block below it has no value of its own.
            for line in text.split(separator: "\n") where !line.hasPrefix(" ") && !line.hasPrefix("#") && !line.hasPrefix("-") {
                let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, !parts[1].isEmpty, !["|", ">", "[", "{"].contains(where: parts[1].hasPrefix) {
                    found[parts[0]] = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                }
            }
        } else if let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
            for (key, value) in o {
                if let s = value as? String { found[key] = s }
                else if let d = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys]) {
                    found[key] = String(decoding: d, as: UTF8.self)
                }
            }
        }
        return item.keys.sorted().map {
            SetupSetting(agent: item.agent, key: $0, value: found[$0] ?? "", file: item.path,
                         editable: item.path == main && found[$0] != nil)
        }
    }
}

/// Adds what one agent has to another. The list asks it which cells can be filled, a click asks it for
/// the plan: one answer for both.
struct SetupAdder {
    let roots: AgentRoots
    let environment: [String: String]
    var inventories: [AgentID: AgentInventory]
    private let library: AgentLibrary?
    private let gives: (LibraryID, AgentID) -> Bool
    private let marketplaces: [AgentID: Set<String>]

    init(roots: AgentRoots, environment: [String: String], inventories: [AgentID: AgentInventory] = [:]) {
        self.roots = roots
        self.environment = environment
        self.inventories = inventories
        library = AgentLibrary.locate(roots: roots)
        gives = library?.giver(roots) ?? { _, _ in false }
        marketplaces = Dictionary(uniqueKeysWithValues: AgentID.allCases.map { ($0, ManagePlanner.marketplaces($0, roots: roots)) })
    }

    /// The row with what its cells cannot do.
    func checked(_ row: SetupRow) -> SetupRow {
        var row = row
        for agent in AgentID.allCases {
            let own = row.items(agent)
            if !own.isEmpty {
                if own.allSatisfy({ ManagePlanner.removeProblem($0, environment: environment) != nil }) {
                    row.blocked[agent] = ManagePlanner.removeProblem(own[0], environment: environment)
                }
            } else if let item = row.items.first, item.kind == .skill,
                      let dir = SyncPlanner.borrowed(item.name, by: agent, roots: roots) {
                row.borrowed[agent] = dir
            } else if let item = row.items.first {
                // A library item is only linked: no need to plan it to know.
                if let id = item.libraryID, id.isNamed(item.name), gives(id, agent) { continue }
                let plan = plan([item], to: agent)
                if plan.steps.isEmpty { row.blocked[agent] = plan.gaps.first ?? "\(agent.rawValue) cannot have it." }
            }
        }
        return row
    }

    func plan(_ items: [AgentItem], to: AgentID, replace: Bool = false) -> SyncPlan {
        var plans: [SyncPlan] = []
        var choices: [AgentID: [SyncChoice]] = [:]
        var hooks: [HookEntry] = []
        var linked: [LibraryID] = []
        for item in items {
            // One copy, linked, where the library has it.
            if !replace, let id = item.libraryID, id.isNamed(item.name), gives(id, to) { linked.append(id); continue }
            switch item.kind {
            case .skill: choices[item.agent, default: []].append(.skill(item.name))
            case .mcp: choices[item.agent, default: []].append(.mcp(item.name))
            case .agent: plans.append(ManagePlanner.copyAgent(item.path, from: item.agent, to: to, roots: roots, replace: replace, held: inventories[to]))
            case .hook:
                if let hook = item.hook { hooks.append(hook) }
                else { plans.append(Self.refusal(to, "\(item.name) is \(item.agent.rawValue)'s own kind of hook and cannot be copied.")) }
            case .plugin:
                plans.append(ManagePlanner.copyPlugin(item, to: to, marketplaces: marketplaces[to] ?? [], roots: roots, environment: environment))
            case .settings: break
            }
        }
        if !linked.isEmpty, let library, let target = LibraryTarget(rawValue: to.rawValue) {
            plans.append(library.setActive([target: linked], on: true, roots: roots))
        }
        for (source, list) in choices.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            plans.append(SyncPlanner.plan(source: source, targets: [to], choices: list, replace: replace, roots: roots))
        }
        if !hooks.isEmpty { plans.append(ManagePlanner.copyHooks(hooks, to: to, roots: roots, held: inventories[to])) }
        return SyncPlan.joined(plans)
    }

    private static func refusal(_ agent: AgentID, _ why: String) -> SyncPlan {
        var plan = SyncPlan()
        plan.gaps = ["\(agent.rawValue): \(why)"]
        return plan
    }
}

@MainActor
@Observable
final class AgentSetupModel {
    /// Posted after something was run or written, so other views read the files again.
    static let changed = Notification.Name("brattyAgentFilesChanged")

    var snapshot = SetupSnapshot() { didSet { refilter() } }
    var loading = false
    var loaded = false
    var tab: SetupTab = .skill {
        didSet {
            guard tab != oldValue else { return }
            selection = []; focus = nil; anchor = nil
            if !SetupStateFilter.choices(tab).contains(stateFilter) { stateFilter = .all }
            refilter()
        }
    }
    var search = "" { didSet { if search != oldValue { refilter() } } }
    var agentFilter: AgentID? { didSet { if agentFilter != oldValue { refilter() } } }
    var stateFilter = SetupStateFilter.all { didSet { if stateFilter != oldValue { refilter() } } }
    /// The rows the list shows; rebuilt only when a filter or the files change.
    private(set) var shown: [SetupRow] = []
    var selection: Set<String> = []
    var focus: String?
    var anchor: String?
    var pending: SetupPending?
    var message: String?
    var failure: String?
    var undo: (label: String, keys: [String], on: Bool, linked: [LibraryTarget: [LibraryID]])?
    var running: Bool { AgentActivity.shared.running }

    @ObservationIgnored let environment: [String: String]
    @ObservationIgnored private let applier: SyncApplier
    var roots: AgentRoots { AgentRoots(environment: environment) }
    var library: AgentLibrary? { snapshot.library ?? AgentLibrary.locate(roots: roots) }

    init(environment: [String: String] = ProcessInfo.processInfo.environment, applier: SyncApplier? = nil) {
        self.environment = environment
        self.applier = applier ?? SyncApplier(environment: environment)
    }

    func reload() { Task { await load() } }

    /// Reads the files off the main thread.
    func load() async {
        loading = true
        let roots = roots
        let environment = environment
        snapshot = await Task.detached { SetupSnapshot.read(roots, environment: environment) }.value
        loading = false
        loaded = true
        let ids = Set(rows.map(\.id))
        selection.formIntersection(ids)
        if let f = focus, !ids.contains(f) { focus = nil }
    }

    // MARK: List

    var rows: [SetupRow] { snapshot.rows[tab] ?? [] }

    private func refilter() {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let agent = agentFilter?.rawValue
        shown = rows.filter { row in
            if !q.isEmpty, !row.searchText.contains(q) { return false }
            let mark = agent.map { row.marks[$0] }
            if let mark, mark == nil || mark == .off && stateFilter == .all && row.library != nil { return false }
            switch stateFilter {
            case .all: return true
            case .on: return mark.map { $0?.isOn == true } ?? row.isOn
            case .off: return mark.map { $0 == .off } ?? !row.isOn
            case .linked: return row.linked
            case .different:
                return !row.differs.isEmpty || row.marks.values.contains { $0 == .missing || $0 == .changed || $0 == .extra }
            case .missing: return row.missingSource
            }
        }
    }

    /// How many of this tab's rows are on for an agent.
    func onCount(_ name: String) -> Int {
        rows.reduce(0) { n, row in
            let mark = row.marks[name]
            return mark?.isOn == true ? n + 1 : n
        }
    }

    var settings: [SetupSetting] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return snapshot.settings.filter {
            (agentFilter == nil || $0.agent == agentFilter) && (q.isEmpty || $0.key.localizedCaseInsensitiveContains(q))
        }
    }

    /// Only what is shown: a filtered-out row is never changed by the bulk bar.
    var selected: [SetupRow] { shown.filter { selection.contains($0.id) } }
    var focused: SetupRow? { focus.flatMap { id in rows.first { $0.id == id } } }

    func click(_ id: String, range: Bool = false) {
        let ids = shown.map(\.id)
        if range, let anchor, let a = ids.firstIndex(of: anchor), let b = ids.firstIndex(of: id) {
            selection.formUnion(ids[min(a, b)...max(a, b)])
        } else {
            selection.formSymmetricDifference([id])
            anchor = id
        }
    }

    func selectAll() {
        let ids = Set(shown.map(\.id))
        if ids.isSubset(of: selection) { selection.subtract(ids) } else { selection.formUnion(ids) }
    }

    // MARK: Changes

    /// The items of these rows, limited to the agent filter.
    private func items(_ rows: [SetupRow], _ agent: AgentID?) -> [AgentItem] {
        rows.flatMap(\.items).filter { agent == nil || $0.agent == agent }
    }

    func count(_ change: AgentChange, _ rows: [SetupRow]) -> Int {
        if tab == .library {
            return rows.filter { !$0.isFolder && (change == .remove || change == .enable && $0.marks.values.contains { $0 != .on }
                || change == .disable && $0.isOn) }.count
        }
        return rows.filter { items([$0], agentFilter).contains { ManagePlanner.can(change, $0) } }.count
    }

    private var targets: [LibraryTarget] {
        if let a = agentFilter, let t = LibraryTarget(rawValue: a.rawValue) { return [t] }
        return LibraryTarget.allCases
    }

    /// At once, with Undo; a sheet only when a step leaves the agent's folder.
    func setOn(_ rows: [SetupRow], _ on: Bool, agent: AgentID? = nil, target: LibraryTarget? = nil,
               remember: Bool = true) async {
        let plan: SyncPlan
        if tab == .library {
            guard let library else { return }
            let ids = rows.filter { !$0.isFolder }.compactMap(\.library?.id)
            plan = library.setActive(ids, on: on, targets: target.map { [$0] } ?? targets, roots: roots)
        } else {
            plan = ManagePlanner.change(on ? .enable : .disable, items: items(rows, agent ?? agentFilter),
                                        roots: roots, environment: environment)
        }
        let label = "Turned \(on ? "on" : "off") " + (rows.count == 1 ? rows[0].name : "\(rows.count) items")
        let pending = SetupPending(title: "Turn \(on ? "on" : "off")", confirm: "Turn \(on ? "On" : "Off")", plans: [plan])
        if plan.steps.contains(where: \.outsideRoot) {
            self.pending = pending
            return
        }
        let ok = await apply(pending, label: label)
        // Library undo is the opposite switch too: same rows, same targets.
        // What the library linked is off by having no link: undo asks the library for it again.
        var linked: [LibraryTarget: [LibraryID]] = [:]
        if tab != .library, !on {
            for item in items(rows, agent ?? agentFilter) {
                if let id = item.libraryID, let target = LibraryTarget(rawValue: item.agent.rawValue) { linked[target, default: []].append(id) }
            }
        }
        undo = ok && remember ? (label, rows.map(\.id), !on, linked) : nil
    }

    func runUndo() async {
        guard let undo else { return }
        self.undo = nil
        if !undo.linked.isEmpty, let library {
            await apply(SetupPending(title: "", confirm: "", plans: [library.setActive(undo.linked, on: true, roots: roots)]), label: "Undone")
        }
        guard rows.contains(where: { row in undo.keys.contains(row.id) && row.items.contains { $0.enabled == !undo.on } }) || tab == .library else { return }
        await setOn(rows.filter { undo.keys.contains($0.id) }, undo.on, remember: false)
    }

    /// A click on an agent's mark: off, on, or copy it there.
    func tapMark(_ row: SetupRow, _ name: String) async {
        if row.library != nil {
            guard !row.isFolder, let target = LibraryTarget(rawValue: name) else { return }
            await setOn([row], row.marks[name] != .on, target: target)
        } else if let agent = AgentID(rawValue: name) {
            if row.items(agent).isEmpty {
                if let why = row.reason(agent) { failure = why } else { copy([row], to: agent) }
            } else if row.items(agent).contains(where: { $0.enabled != nil }) {
                await setOn([row], row.marks[name] == .off, agent: agent)
            }
        }
    }

    func askRemove(_ rows: [SetupRow]) {
        guard !rows.isEmpty else { return }
        if tab == .library { return askDelete(rows.compactMap(\.library?.id)) }
        let all = items(rows, agentFilter).filter { ManagePlanner.can(.remove, $0) }
        guard !all.isEmpty else {
            let why = rows.flatMap { row in AgentID.allCases.filter { agentFilter == nil || $0 == agentFilter }.compactMap(row.reason) }
            failure = why.first ?? "Nothing here can be removed."
            return
        }
        let roots = roots, environment = environment
        let remove = { [ManagePlanner.change(.remove, items: all, roots: roots, environment: environment)] }
        let n = rows.count == 1 ? rows[0].name : "\(rows.count) items"
        var notes: [String] = []
        if all.contains(where: { $0.hook?.isBratty == true }) {
            notes.append("Without Bratty's hooks, panes no longer show when an agent is working, done or waiting for you.")
        }
        var pending = SetupPending(title: "Remove \(n)?", confirm: "Remove \(rows.count == 1 ? rows[0].name : "\(rows.count) items")",
                                   plans: remove(), notes: notes, again: remove, destructive: true)
        pending.effects = all.map { item in
            let what: String
            if item.libraryID != nil {
                what = "Turned off here. The original stays in the library."
            } else if item.isSymlink {
                var target = item.linkTarget ?? item.path
                if target.hasSuffix("/SKILL.md") { target = (target as NSString).deletingLastPathComponent }
                what = "Link removed. The original stays at \(DashPath.show(target))"
            } else if item.kind == .skill || item.kind == .agent {
                what = "Moved to the Trash"
            } else if item.kind == .plugin {
                what = "Uninstalled"
            } else {
                what = "Entry removed from \(DashPath.show(item.path))"
            }
            return SetupEffect(kind: item.kind, name: item.hook.map { $0.event + ($0.matcher.map { " [\($0)]" } ?? "") } ?? item.name,
                               agent: item.agent.rawValue, what: what)
        }
        let shared = all.compactMap(\.libraryID)
        if !shared.isEmpty, let library {
            let agents = Set(all.filter { $0.libraryID != nil }.map(\.agent.rawValue)).sorted().joined(separator: ", ")
            pending.confirm = "Remove from \(agents)"
            pending.notes.append("The original stays in the library.")
            let other = all.filter { $0.libraryID == nil }
            var plans = [library.setActive(shared, on: false, targets: LibraryTarget.allCases, roots: roots)]
            if !other.isEmpty {
                plans.append(ManagePlanner.change(.remove, items: other, roots: roots, environment: environment))
            }
            pending.alternate = ("Remove from all agents", plans)
        }
        self.pending = pending
    }

    func askDelete(_ ids: [LibraryID]) {
        guard let library, !ids.isEmpty else { return }
        let lose = (snapshot.rows[.library] ?? []).filter { $0.library.map { ids.contains($0.id) } == true }
            .flatMap { $0.marks.filter { $0.value == .on || $0.value == .changed }.keys }
        let agents = Set(lose).sorted().joined(separator: ", ")
        let what = ids.count == 1 ? ids[0].name : "\(ids.count) items"
        pending = SetupPending(title: "Delete \(what) from the library?", confirm: "Delete \(what)",
                               plans: [library.delete(ids, roots: roots)],
                               notes: [agents.isEmpty ? "No agent uses it now." : "These agents lose it: \(agents).",
                                       "Sources go to the Trash."],
                               effects: (snapshot.rows[.library] ?? []).filter { $0.library.map { ids.contains($0.id) } == true }
                                   .map { row in
                                       let on = row.marks.filter { $0.value == .on || $0.value == .changed }.keys.sorted()
                                       return SetupEffect(kind: row.library.flatMap { ItemKind(rawValue: $0.id.kind.rawValue) },
                                                          name: row.name, agent: on.joined(separator: ", "),
                                                          what: row.missingSource ? "Removed from the list" : "Source moved to the Trash")
                                   },
                               destructive: true)
    }

    /// "Clean up N missing entries": list entries whose source is gone.
    func askCleanUp() {
        guard let library else { return }
        let ids = snapshot.missingSources
        pending = SetupPending(title: "Clean up \(ids.count) missing entries?", confirm: "Clean Up \(ids.count) Entries",
                               plans: [library.delete(ids, roots: roots)],
                               notes: ["The list names these, but their source is gone. Only the entries and dead links are removed."],
                               destructive: true)
    }

    func askSync(_ targets: [LibraryTarget]) {
        guard let library, !targets.isEmpty else { return }
        let plan = library.sync(targets: targets, roots: roots)
        pending = SetupPending(title: "Sync \(targets.map(\.rawValue).joined(separator: ", "))",
                               confirm: "Make \(plan.steps.count) Changes", plans: [plan])
    }

    func fix(_ problem: LibraryProblem) {
        guard let plan = problem.fix else { return }
        pending = SetupPending(title: problem.message, confirm: "Fix", plans: [plan])
    }

    /// Copies rows from one agent that has them; `from` forces whose version wins.
    func copy(_ rows: [SetupRow], to: AgentID, from: AgentID? = nil) {
        var items: [AgentItem] = []
        var notes: [String] = []
        var replace = false
        for row in rows {
            guard let item = row.items.first(where: { $0.agent != to && (from == nil || $0.agent == from) }) else { continue }
            if from == nil, !row.items(to).isEmpty { notes.append("\(row.name): \(to.rawValue) has it already."); continue }
            if from == nil, let why = row.reason(to) { notes.append("\(row.name): \(why)"); continue }
            replace = replace || !row.items(to).isEmpty
            items.append(item)
        }
        guard !items.isEmpty else { failure = notes.first ?? "Nothing to copy."; return }
        let left = notes.count
        if left > 3 { notes = notes.prefix(3) + ["and \(left - 3) more are left out."] }
        let roots = roots, environment = environment, all = items, over = replace
        let plan = { [SetupAdder(roots: roots, environment: environment).plan(all, to: to, replace: over)] }
        pending = SetupPending(title: "Copy to \(to.rawValue)",
                               confirm: replace ? "Replace in \(to.rawValue)" : "Copy to \(to.rawValue)",
                               plans: plan(), notes: notes, again: plan)
    }

    func addToLibrary(_ row: SetupRow) {
        guard let library, let item = row.items.first,
              let kind = LibraryKind(rawValue: item.kind.rawValue), kind == .skill || kind == .agent,
              let target = LibraryTarget(rawValue: item.agent.rawValue) else { return }
        let path = kind == .skill && item.path.hasSuffix("/SKILL.md")
            ? (item.path as NSString).deletingLastPathComponent : item.path
        pending = SetupPending(title: "Add \(row.name) to the library", confirm: "Add to Library",
                               plans: [library.add(from: path, kind: kind, targets: [target], roots: roots)],
                               notes: ["It moves into the library and is linked back."])
    }

    func askMove() {
        guard let move = snapshot.move else { return }
        var p = SetupPending(title: "Move the library into Bratty", confirm: "Move Library",
                             plans: [move.plan], notes: [move.text])
        // One row per agent: the steps themselves are behind Show details.
        p.effects = move.counts.map { name, count in
            SetupEffect(kind: .skill, name: name, agent: name == "library" ? "" : name,
                        what: "\(count) link\(count == 1 ? "" : "s") to the copy")
        }
        p.chooseAfter = move.to
        pending = p
    }

    func createLibrary(at root: String) {
        var p = SetupPending(title: "Create a library", confirm: "Create Library",
                             plans: [AgentLibrary.create(at: root, roots: roots)])
        p.chooseAfter = root
        pending = p
    }

    func chooseLibrary(_ root: String) {
        do { try AgentLibrary.choose(root, roots: roots) }
        catch { failure = (error as? SyncError)?.message ?? error.localizedDescription }
        reload()
    }

    /// Runs the plans in order and stops at the first failure. The sheet showed the real paths.
    @discardableResult
    func apply(_ pending: SetupPending, alternate: Bool = false, label: String? = nil) async -> Bool {
        guard !running else { return false }
        var plans = alternate ? pending.alternate?.plans ?? [] : pending.plans
        if !alternate, let fresh = pending.again?() {
            var now = pending
            now.plans = fresh
            // Never something the sheet did not say.
            guard now.lines == pending.lines else {
                failure = "The files changed in the meantime. Check the list and confirm again."
                self.pending = now
                return false
            }
            plans = fresh
        }
        self.pending = nil
        message = nil
        failure = nil
        undo = nil
        AgentActivity.shared.running = true
        var done = 0
        var problem: String?
        var output: [String] = []
        for plan in plans where problem == nil {
            let outcome = await applier.apply(plan, allowOutside: true)
            done += outcome.done.count
            output += outcome.done
            problem = outcome.failure
        }
        AgentActivity.shared.running = false
        let gaps = plans.flatMap(\.gaps)
        if let problem { failure = "Stopped at: " + problem }
        else if done == 0 { failure = gaps.isEmpty ? "Nothing to change." : gaps.joined(separator: "\n") }
        else {
            message = ([label ?? "Done: \(done) change\(done == 1 ? "" : "s")"] + gaps).joined(separator: "\n")
            selection = []
            if let root = pending.chooseAfter { try? AgentLibrary.choose(root, roots: roots) }
        }
        await load()
        NotificationCenter.default.post(name: Self.changed, object: nil)
        return problem == nil && done > 0
    }

    // MARK: Editors and adding

    /// Saves a file; false keeps the editor's text, with the reason shown.
    func save(_ path: String, old: String?, new: String, agent: AgentID) async -> Bool {
        let plan = ManagePlanner.saveFile(path, old: old, new: new, agent: agent, roots: roots)
        if plan.steps.isEmpty { failure = plan.gaps.joined(separator: "\n"); return false }
        return await apply(SetupPending(title: "", confirm: "", plans: [plan]), label: "Saved")
    }

    func setSetting(_ key: String, _ value: String?, agent: AgentID) async {
        let plan = ManagePlanner.setting(key, value: value, agent: agent, roots: roots)
        await apply(SetupPending(title: "", confirm: "", plans: [plan]),
                    label: value == nil ? "Removed \(key)" : "Saved \(key)")
    }

    func saveMCP(_ name: String, target: String, agent: AgentID) async {
        let plan = ManagePlanner.editMCP(name, target: target, agent: agent, roots: roots)
        await apply(SetupPending(title: "", confirm: "", plans: [plan]), label: "Saved \(name)")
    }

    /// Adds the new hook first, then removes the old one, so a failure loses nothing.
    func saveHook(_ old: HookEntry, event: String, matcher: String, command: String) async {
        guard event != old.event || matcher != (old.matcher ?? "") || command != old.command else { return }
        let add = ManagePlanner.addHook(event: event, matcher: matcher, command: command, agent: old.agent, roots: roots)
        guard await apply(SetupPending(title: "", confirm: "", plans: [add]), label: "Saved hook") else { return }
        guard let now = ManagePlanner.hooks(old.agent, roots: roots).first(where: {
            $0.event == old.event && $0.matcher == old.matcher && $0.command == old.command
        }) else { return }
        await apply(SetupPending(title: "", confirm: "", plans: [ManagePlanner.removeHook(now, roots: roots)]),
                    label: "Saved hook")
    }

    func ask(_ title: String, _ confirm: String, _ agents: [AgentID], _ plan: (AgentID) -> SyncPlan) {
        pending = SetupPending(title: title, confirm: confirm, plans: agents.map(plan))
    }

    var marketplaces = ""

    func listMarketplaces(_ agent: AgentID) async {
        guard !running, let argv = ManagePlanner.marketplaceList(agent) else {
            marketplaces = "\(agent.rawValue) has no marketplaces."
            return
        }
        AgentActivity.shared.running = true
        let r = await AgentRunner.run(argv, environment: environment)
        AgentActivity.shared.running = false
        marketplaces = r.output.isEmpty ? "No output." : r.output
    }
}
