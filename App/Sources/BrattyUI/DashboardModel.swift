import AppKit
import BrattyInspect
import BrattyPrivateFile
import BrattyProjects
import BrattySessions
import Observation

public enum DashboardPage: String, CaseIterable {
    case overview, projects, activity, tasks, agents
    /// The workspace picked under "Open" in the navigation.
    case terminals

    static let listed: [DashboardPage] = [.overview, .projects, .activity, .tasks, .agents]

    var title: String { self == .agents ? "Agent Setup" : rawValue.capitalized }
    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .projects: "folder"
        case .activity: "clock"
        case .tasks: "checklist"
        case .agents: "slider.horizontal.3"
        case .terminals: "terminal"
        }
    }
}

enum RepoFilter: String, CaseIterable {
    case all = "All", attention = "Needs attention", changed = "Changed", behind = "Behind"
    case unpushed = "Unpushed", active = "Active", pinned = "Pinned"
}

enum RepoSort: String, CaseIterable { case name = "Name", commit = "Last commit", changes = "Changes" }

enum BulkAction: String { case fetch = "Fetch", pull = "Pull", push = "Push" }

/// One open agent: in a pane, or outside Bratty and writing its session file right now.
struct LiveRow: Identifiable {
    enum State { case needsYou, failed, working, done, idle }

    var id: String
    /// nil: it runs outside Bratty.
    var paneID: String?
    var agent: String
    var project: String
    var title = ""
    var doing: String
    var since: Date?
    /// Tokens in the agent's context window.
    var context: Int?
    /// Where the agent works.
    var path: String?
    var state: State
    var todos: [InspectTodo] = []
    /// Its running subagents and background shells.
    var side: [InspectLive] = []

    var needsYou: Bool { state == .needsYou }
    var failed: Bool { state == .failed }
}

/// Repo names, commit text, diffs and transcripts are untrusted: shown as plain text, control characters gone.
func plainText(_ s: String, lines: Bool = false) -> String {
    String(String.UnicodeScalarView(s.unicodeScalars.compactMap { u -> Unicode.Scalar? in
        if lines, u == "\n" || u == "\t" { return u }
        if u == "\n" || u == "\t" { return " " }
        // Bidi overrides too: they reorder what is read.
        if u.properties.generalCategory == .control || (0x202A...0x202E).contains(u.value)
            || (0x2066...0x2069).contains(u.value) { return nil }
        return u
    }))
}

@MainActor @Observable
final class DashboardModel {
    @ObservationIgnored weak var controller: BrattyController?
    @ObservationIgnored private let store: ProjectStore
    @ObservationIgnored let git: GitClient
    @ObservationIgnored private let cacheFile: URL

    var page = DashboardPage.overview
    /// The window was closed (it is kept for the next time).
    var closed = false
    private(set) var state = ProjectState()
    private(set) var stateError: String?
    var repos: [String: RepoStatus] = [:]
    private(set) var scanning = false
    var lastScan: Date?
    var busy: Set<String> = []
    @ObservationIgnored private var autoFetching = false
    var failures: [String: String] = [:]
    var usage: UsageReport?

    // Projects page
    var search = ""
    var filter = RepoFilter.all
    var sort = RepoSort.name
    var checked: Set<String> = []
    /// Folder groups closed on the Projects page.
    var collapsed: Set<String> = []
    var focused: String? { didSet { if focused != oldValue { clearDetail() } } }
    var pushConfirm: [String]?
    /// Detail of the focused repo.
    var changes: [FileChange] = []
    var chosen: Set<String> = []
    var commits: [RepoCommit] = []
    var branches: [String] = []
    var diff: (file: String, text: String)?
    var message = ""
    var detailError: String?

    var activityQuery = ""
    var activityAgent = ""
    var activityRepo = ""
    var taskRepo = ""

    /// Pictures and tests show made-up rows instead of the app's panes and history.
    var sampleLive: [LiveRow]?
    var sampleSessions: [SessionRecord]?

    init(controller: BrattyController, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.controller = controller
        let dir = controller.paths.stateDir
        store = ProjectStore(file: dir.appendingPathComponent("projects.json"))
        cacheFile = dir.appendingPathComponent("usage-cache.json")
        git = GitClient(environment: environment)
        do { state = try store.load() } catch { stateError = error.localizedDescription }
    }

    /// The side panel's board wrote the store: read it again, or the next save here undoes that.
    func reload() { if let fresh = try? store.load() { state = fresh } }

    private func change(_ edit: (inout ProjectState) -> Void) {
        edit(&state)
        do { try store.save(state) } catch { stateError = "Could not save: \(error.localizedDescription)" }
    }

    // MARK: Repos

    func addRoot(_ url: URL) async {
        let path = (url.path as NSString).standardizingPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }
        if !state.roots.contains(path) { change { $0.roots.append(path) } }
        await scan()
    }

    func removeRoot(_ path: String) async {
        change { $0.roots.removeAll { $0 == path } }
        await scan()
    }

    /// Finds the repos below every root and reads their status, row by row.
    func scan() async {
        guard !scanning else { return }
        scanning = true
        // One more pass only when the folders or rules changed while this one ran, so it cannot run forever.
        var scanned: ProjectState
        repeat {
            scanned = state
            await scanOnce(scanned)
        } while scanned.roots != state.roots || scanned.exclude != state.exclude
            || scanned.maxDepth != state.maxDepth || scanned.hidden != state.hidden
        scanning = false
        lastScan = Date()
    }

    private func scanOnce(_ state: ProjectState) async {
        let found = await Task.detached {
            // A repo off the list is not read again either.
            var seen = state.hidden
            let rules = FolderRules(state.exclude)
            return state.roots.flatMap { root in
                RepoScanner.find(in: root, maxDepth: state.maxDepth, rules: rules).map { (path: $0, root: root) }
            }.filter { seen.insert($0.path).inserted }
        }.value
        let paths = Set(found.map(\.path))
        repos = repos.filter { paths.contains($0.key) }
        checked.formIntersection(paths)
        if let f = focused, !paths.contains(f) { focused = nil }
        await read(found)
    }

    private func read(_ list: [(path: String, root: String)]) async {
        let git = git
        let (stream, out) = AsyncStream.makeStream(of: RepoStatus.self)
        Task.detached {
            await git.statuses(list) { out.yield($0) }
            out.finish()
        }
        for await s in stream { repos[s.path] = s }
    }

    private func root(of path: String) -> String {
        state.roots.first { path == $0 || path.hasPrefix($0 + "/") } ?? (path as NSString).deletingLastPathComponent
    }

    func reread(_ path: String) async {
        repos[path] = await git.status(path, root: root(of: path))
    }

    func needsAttention(_ r: RepoStatus) -> String? {
        if r.error != nil { return "Cannot be read" }
        if r.conflicts > 0 { return "\(r.conflicts) conflicts" }
        if r.ahead > 0, r.behind > 0 { return "Diverged: \(r.ahead) ahead, \(r.behind) behind" }
        if r.behind > 0 { return "\(r.behind) behind" }
        if r.changeCount > 0, let d = r.lastCommit?.date, Date().timeIntervalSince(d) > 3 * 86400 {
            return "Uncommitted for \(Int(Date().timeIntervalSince(d) / 86400)) days"
        }
        return nil
    }

    /// The repos that ask for something, hidden ones aside, by name.
    var attention: [(repo: RepoStatus, why: String)] {
        repos.values.filter { !state.hidden.contains($0.path) }
            .compactMap { r in needsAttention(r).map { (repo: r, why: $0) } }
            .sorted { $0.repo.name < $1.repo.name }
    }

    func show(repo path: String) {
        page = .projects
        filter = .all
        search = ""
        focused = path
    }

    func lastActivity(_ path: String) -> Date? {
        sessions.first { $0.cwd == path || $0.cwd?.hasPrefix(path + "/") == true }?.updatedAt
    }

    func isRunning(_ path: String) -> Bool {
        panes.contains { p in (p.cwd == path || p.cwd?.hasPrefix(path + "/") == true) && p.display != .idle }
    }

    /// What the list shows, grouped by folder, pinned first.
    var shown: [RepoStatus] {
        repos.values.filter { r in
            if !search.isEmpty, !"\(r.group)/\(r.name) \(r.branch ?? "")".localizedCaseInsensitiveContains(search) { return false }
            return matches(r, filter)
        }.sorted { a, b in
            if a.group != b.group { return a.group.localizedStandardCompare(b.group) == .orderedAscending }
            let pa = state.pinned.contains(a.path), pb = state.pinned.contains(b.path)
            if pa != pb { return pa }
            switch sort {
            case .name: break
            case .commit:
                let x = a.lastCommit?.date ?? .distantPast, y = b.lastCommit?.date ?? .distantPast
                if x != y { return x > y }
            case .changes: if a.changeCount != b.changeCount { return a.changeCount > b.changeCount }
            }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    func matches(_ r: RepoStatus, _ filter: RepoFilter) -> Bool {
        if state.hidden.contains(r.path) { return false }
        switch filter {
        case .all: return true
        case .attention: return needsAttention(r) != nil
        case .changed: return r.changeCount > 0
        case .behind: return r.behind > 0
        case .unpushed: return r.ahead > 0
        case .active: return isRunning(r.path)
        case .pinned: return state.pinned.contains(r.path)
        }
    }

    /// The shown rows whose group is open.
    var visible: [RepoStatus] { shown.filter { !collapsed.contains($0.group) } }

    /// Checked rows that are on screen: a filtered-out or folded repo is never acted on.
    var selection: [String] { visible.map(\.path).filter(checked.contains) }

    /// Agents that are working in this repo or did in the last week.
    func recentAgents(_ path: String) -> [String] {
        let inside = { (cwd: String?) in cwd == path || cwd?.hasPrefix(path + "/") == true }
        let week = Date().addingTimeInterval(-7 * 86400)
        var found = Set(sessions.filter { inside($0.cwd) && ($0.updatedAt ?? .distantPast) > week }.map(\.agent.rawValue))
        found.formUnion(live.filter { inside($0.path) }.map(\.agent))
        return found.sorted()
    }

    func toggle(_ path: String) { if checked.remove(path) == nil { checked.insert(path) } }

    /// Off the list, or back on it with the next scan. Nothing on disk changes.
    func setHidden(_ paths: [String], _ hide: Bool) {
        change { if hide { $0.hidden.formUnion(paths) } else { $0.hidden.subtract(paths) } }
        guard hide else { return }
        drop(paths)
    }

    private func drop(_ paths: [String]) {
        checked.subtract(paths)
        if let focused, paths.contains(focused) { self.focused = nil }
        for path in paths { repos[path] = nil; failures[path] = nil }
    }

    func setDepth(_ depth: Int) { change { $0.maxDepth = depth } }

    /// Adds a rule, or puts it in the place of `old`. What it leaves out goes at once.
    /// Returns what is wrong with it, if anything.
    @discardableResult
    func setRule(_ rule: String, replacing old: String? = nil) -> String? {
        let rule = rule.trimmingCharacters(in: .whitespaces)
        if let problem = FolderRules.problem(rule) { return problem }
        change { s in
            if let old, let i = s.exclude.firstIndex(of: old) { s.exclude[i] = rule } else if !s.exclude.contains(rule) { s.exclude.append(rule) }
        }
        let rules = FolderRules([rule])
        drop(repos.keys.filter { path in excluded(path, by: rules) })
        return nil
    }

    func removeRule(_ rule: String) { change { $0.exclude.removeAll { $0 == rule } } }

    /// The repo or a folder above it is left out.
    private func excluded(_ path: String, by rules: FolderRules) -> Bool {
        state.roots.contains { root in
            guard path.hasPrefix(root + "/") else { return false }
            var folder = path
            while folder.count > root.count {
                if rules.excludes(folder, below: root) { return true }
                folder = (folder as NSString).deletingLastPathComponent
            }
            return false
        }
    }

    /// How many repositories each rule leaves out now, looking as deep as the scan does.
    func countExcluded() async -> [String: Int] {
        let state = state
        let all = await Task.detached { state.roots.flatMap { RepoScanner.find(in: $0, maxDepth: state.maxDepth) } }.value
        return Dictionary(uniqueKeysWithValues: Set(state.exclude).map { rule in
            let rules = FolderRules([rule])
            return (rule, all.count { excluded($0, by: rules) })
        })
    }

    func setPinned(_ paths: [String], _ pin: Bool) {
        change { if pin { $0.pinned.formUnion(paths) } else { $0.pinned.subtract(paths) } }
    }

    func setAutoFetch(_ on: Bool) { change { $0.autoFetch = on } }

    /// Fetches run 8 at a time; pull and push one after the other. A failure stays on its row and
    /// does not stop the rest.
    func run(_ action: BulkAction, on paths: [String]) async {
        let paths = paths.filter { !busy.contains($0) }
        busy.formUnion(paths)
        await withTaskGroup(of: Void.self) { group in
            var rest = paths.makeIterator()
            func next() {
                guard let path = rest.next() else { return }
                group.addTask { @MainActor in await self.run(action, one: path) }
            }
            for _ in 0..<(action == .fetch ? 8 : 1) { next() }
            for await _ in group { next() }
        }
    }

    private func run(_ action: BulkAction, one path: String) async {
        failures[path] = nil
        do {
            switch action {
            case .fetch: try await git.fetch(path)
            case .pull: try await git.pull(path)
            case .push: try await git.push(path)
            }
        } catch {
            failures[path] = "\(action.rawValue) failed: \(error.localizedDescription)"
        }
        await reread(path)
        busy.remove(path)
    }

    /// The timer's fetch of every repo that is not hidden. It runs beside the rescan; nil while the
    /// last round is still going.
    @discardableResult
    func autoFetchRound() -> Task<Void, Never>? {
        guard !autoFetching else { return nil }
        autoFetching = true
        return Task {
            await run(.fetch, on: repos.keys.filter { !state.hidden.contains($0) })
            autoFetching = false
        }
    }

    // MARK: Detail

    private func clearDetail() {
        changes = []; chosen = []; commits = []; branches = []; diff = nil; message = ""; detailError = nil
    }

    func loadDetail() async {
        guard let path = focused else { return }
        do {
            let c = try await git.changes(path)
            let log = try await git.log(path, limit: 8)
            let b = try await git.branches(path)
            guard focused == path else { return }
            let fresh = changes.isEmpty
            changes = c; commits = log; branches = b
            chosen = fresh ? Set(c.map(\.id)) : chosen.intersection(c.map(\.id))
            // The first change is open without a click.
            if fresh, diff == nil, let first = c.first { await showDiff(first) }
        } catch {
            if focused == path { detailError = error.localizedDescription }
        }
    }

    func showDiff(_ file: FileChange) async {
        guard let path = focused else { return }
        let text: String
        do { text = try await git.diff(path, file: file) } catch { text = error.localizedDescription }
        if focused == path { diff = (file.path, plainText(text, lines: true)) }
    }

    func commit() async {
        guard let path = focused, !busy.contains(path) else { return }
        busy.insert(path)
        defer { busy.remove(path) }
        detailError = nil
        do {
            try await git.commit(path, files: changes.filter { chosen.contains($0.id) }, message: message)
            message = ""; diff = nil; changes = []
        } catch {
            detailError = error.localizedDescription
        }
        await reread(path)
        await loadDetail()
    }

    func switchBranch(_ branch: String) async {
        guard let path = focused else { return }
        detailError = nil
        do { try await git.switchBranch(path, to: branch) } catch { detailError = error.localizedDescription }
        changes = []
        await reread(path)
        await loadDetail()
    }

    // MARK: Agents and sessions

    var panes: [Pane] { controller?.model.workspaces.flatMap(\.panes) ?? [] }

    var live: [LiveRow] {
        if let sampleLive { return sampleLive }
        return liveRows()
    }

    var sessions: [SessionRecord] {
        sampleSessions ?? (controller?.history.sessions ?? []).filter { !$0.isHidden }
    }

    var openSessions: Set<String> { controller?.openClaudeSessions() ?? [] }

    /// What the open agents' session files say, by path (DashboardAgents.swift).
    var watched: [String: WatchedSession] = [:]
    @ObservationIgnored var readers: [String: SessionInspector] = [:]
    @ObservationIgnored var watching = false
    @ObservationIgnored private var readingUsage = false

    /// The (selected) workspace, in the Dashboard itself: working here never changes the window.
    func show(_ ws: Workspace) { page = .terminals }

    func goTo(pane id: String) {
        guard let c = controller, let p = panes.first(where: { $0.id == id }) else { return }
        c.focus(p)
        page = .terminals
    }

    func resume(_ id: String) {
        guard let c = controller else { return }
        if let p = c.pane(session: id) { return goTo(pane: p.id) }
        c.history.resume(id) { [weak self] ws in if let ws { self?.show(ws) } }
    }

    func loadUsage() async {
        guard let paths = controller?.paths, sampleSessions == nil, !readingUsage else { return }
        readingUsage = true
        defer { readingUsage = false }
        let pi = Dictionary(uniqueKeysWithValues: paths.piRoots.map { ($0.key.rawValue, $0.value) })
        let claude = paths.claudeProjects, codex = paths.codexHome, cache = cacheFile
        usage = await Task.detached(priority: .utility) {
            UsageReader.scan(claudeProjects: claude, codexHome: codex, piRoots: pi, cache: cache)
        }.value
    }

    /// Start an agent (or a plain shell) at a repo.
    @discardableResult
    func open(_ path: String, agent: String?) -> Workspace? {
        guard let c = controller else { return nil }
        let ws = c.newWorkspace(cwd: path, command: agent.map { AgentTools.command(for: $0) })
        show(ws)
        return ws
    }

    var agents: [String] {
        let found = AgentTools.names.filter { AgentTools.path(for: $0) != nil }
        return found.isEmpty ? ["claude"] : found
    }

    // MARK: Tasks

    func addTask(_ title: String, repo: String?) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        change { $0.tasks.append(ProjectTask(repo: repo, title: title)) }
    }

    func update(_ id: UUID, _ edit: (inout ProjectTask) -> Void) {
        change { s in
            guard let i = s.tasks.firstIndex(where: { $0.id == id }) else { return }
            edit(&s.tasks[i])
        }
    }

    func move(_ id: UUID, to column: ProjectTask.State) {
        update(id) { $0.state = column; $0.finishedAt = column == .done ? Date() : nil }
    }

    func deleteTask(_ id: UUID) { change { $0.tasks.removeAll { $0.id == id } } }

    /// The shell line that starts `agent` with the task as its prompt. The line is typed into a
    /// terminal, which drops one over about 1024 bytes: a long prompt goes through a private file
    /// in `dir` that the line reads as one argument and deletes (zsh, bash and fish).
    static func handOverCommand(agent: String, text: String, dir: URL) throws -> String {
        var prompt = plainText(text, lines: true).replacingOccurrences(of: "\t", with: " ")
        // A space, not "--": not every agent CLI takes "--", and none reads " -x" as an option.
        if prompt.hasPrefix("-") { prompt = " " + prompt }
        let program = AgentTools.command(for: agent)
        let line = program + " " + ClaudeCommand.shellQuote(prompt)
        if line.utf8.split(separator: 10).allSatisfy({ $0.count <= 900 }) { return line }
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        for old in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let date = (try? old.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, Date().timeIntervalSince(date) > 86400 { try? fm.removeItem(at: old) }
        }
        let file = dir.appendingPathComponent(UUID().uuidString + ".txt")
        try PrivateFile.create(file, Data(prompt.utf8))
        let path = ClaudeCommand.shellQuote(file.path)
        // `command`: an alias of cat or rm in the user's shell must not get in the way.
        return program + " \"$(command cat \(path) && command rm -f \(path))\""
    }

    /// False when the task has no repo (the card asks for one first) or the prompt could not be
    /// saved (`stateError` says why).
    @discardableResult
    func handOver(_ id: UUID, to agent: String) -> Bool {
        guard let c = controller, let task = state.tasks.first(where: { $0.id == id }), let repo = task.repo else { return false }
        let text = task.notes.isEmpty ? task.title : task.title + "\n\n" + task.notes
        let command: String
        do { command = try Self.handOverCommand(agent: agent, text: text, dir: c.paths.stateDir.appendingPathComponent("prompts")) }
        catch {
            stateError = "Could not save the prompt: \(error.localizedDescription)"
            return false
        }
        let ws = c.newWorkspace(cwd: repo, command: command)
        update(id) { $0.state = .doing; $0.finishedAt = nil; $0.session = ws.panes.first?.id }
        show(ws)
        return true
    }
}
