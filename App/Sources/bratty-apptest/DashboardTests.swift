import AppKit
import BrattyHooks
import BrattyProjects
import SwiftUI
@testable import BrattyInspect
@testable import BrattySessions
@testable import BrattyUI

// `bratty-apptest --dashboard` and `--dashboard-shots D`: temp repos, a temp state dir, made-up data.

@MainActor
func runDashboard() async -> Int32 {
    let r = Report()
    r.section = "dashboard"
    let fm = FileManager.default
    let env = ProcessInfo.processInfo.environment
    guard let sinkDir = env["BRATTY_SINK_DIR"] else { print("needs apptest.sh"); return 2 }
    let base = fm.temporaryDirectory.appendingPathComponent("bratty-dash-" + UUID().uuidString).resolvingSymlinksInPath()
    defer { try? fm.removeItem(at: base) }
    let root = base.appendingPathComponent("root").path
    var gitEnv = env
    gitEnv["HOME"] = base.path
    gitEnv["GIT_CONFIG_GLOBAL"] = "/dev/null"
    gitEnv["GIT_CONFIG_NOSYSTEM"] = "1"
    for (k, v) in ["GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.com",
                   "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.com"] {
        gitEnv[k] = v
        setenv(k, v, 1)
    }
    func git(_ dir: String, _ args: String...) async {
        _ = await runProcess("/usr/bin/git", ["-C", dir] + args, env: gitEnv)
    }
    func put(_ path: String, _ text: String) { try? text.write(toFile: path, atomically: true, encoding: .utf8) }
    let remote = base.appendingPathComponent("remote.git").path
    let names = ["alpha", "beta", "gamma"]
    for name in names {
        let dir = root + "/" + name
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await git(dir, "init", "-b", "main")
        put(dir + "/a.txt", "one\n")
        put(dir + "/b.txt", "one\n")
        await git(dir, "add", "-A")
        await git(dir, "commit", "-m", "first")
    }
    // alpha can pull; beta's upstream is gone, so its pull fails.
    _ = await runProcess("/usr/bin/git", ["clone", "--bare", root + "/alpha", remote], env: gitEnv)
    await git(root + "/alpha", "remote", "add", "origin", remote)
    await git(root + "/alpha", "fetch", "origin")
    await git(root + "/alpha", "branch", "--set-upstream-to=origin/main")
    await git(root + "/beta", "remote", "add", "origin", base.path + "/missing.git")
    await git(root + "/beta", "config", "branch.main.remote", "origin")
    await git(root + "/beta", "config", "branch.main.merge", "refs/heads/main")

    let c = makeController()
    c.openDashboard()
    let first = c.dashboardWindow
    c.openDashboard(.tasks)
    let model = c.dashboardModel!
    r.check("one window", first != nil && c.dashboardWindow === first && model.page == .tasks)
    r.check("headless never shows it", first?.isVisible == false)

    await model.addRoot(URL(fileURLWithPath: root))
    await waitFor(10) { !model.scanning && model.repos.count == 3 }
    r.check("scan finds 3", model.shown.map(\.name) == names, "\(model.shown.map(\.name))")

    let alpha = root + "/alpha", beta = root + "/beta", gamma = root + "/gamma"
    put(gamma + "/a.txt", "two\n")
    put(gamma + "/b.txt", "two\n")
    await model.reread(gamma)
    model.filter = .changed
    r.check("filter changed", model.shown.map(\.path) == [gamma])
    model.filter = .all
    model.search = "bet"
    r.check("search", model.shown.map(\.path) == [beta])
    model.checked = [alpha, beta]
    r.check("selection is what is shown", model.selection == [beta])
    model.search = ""

    await model.run(.pull, on: [beta, alpha])
    r.check("one failure does not stop the others", model.failures[beta] != nil && model.failures[alpha] == nil
            && model.busy.isEmpty, "\(model.failures)")

    model.focused = gamma
    await model.loadDetail()
    model.chosen = Set(model.changes.filter { $0.path == "a.txt" }.map(\.id))
    model.message = "only a"
    await model.commit()
    r.check("commit one of two", model.changes.map(\.path) == ["b.txt"] && model.commits.first?.subject == "only a",
            "\(model.changes) \(model.detailError ?? "")")

    // Rules and depth: what they leave out goes at once and stays away.
    r.check("a bad expression is refused", model.setRule("/(/") != nil && model.state.exclude.isEmpty)
    r.check("a rule takes repos off at once", model.setRule("alph*") == nil && model.repos[alpha] == nil)
    await model.scan()
    r.check("and after a rescan", model.shown.map(\.name) == ["beta", "gamma"], "\(model.shown.map(\.name))")
    let counted = await model.countExcluded()
    r.check("the rule says how many", counted == ["alph*": 1], "\(counted)")
    model.removeRule("alph*")
    await model.scan()
    r.check("back without the rule", model.repos.count == 3)
    model.setHidden([beta], true)
    r.check("removed from the list at once, files stay", model.repos[beta] == nil && fm.fileExists(atPath: beta + "/a.txt"))
    model.setPinned([gamma], true)
    await model.scan()
    r.check("hidden stays hidden", model.shown.map(\.name) == ["gamma", "alpha"], "\(model.shown.map(\.name))")

    model.addTask("-n \"quoted\" it's\nsecond $(line)", repo: nil)
    let id = model.state.tasks[0].id
    r.check("no repo, no hand over", !model.handOver(id, to: "claude") && model.state.tasks[0].state == .todo)
    model.update(id) { $0.repo = gamma }
    r.check("handed over", model.handOver(id, to: "claude") && model.state.tasks[0].state == .doing)
    let prompts = base.appendingPathComponent("prompts")
    let line = (try? DashboardModel.handOverCommand(agent: "claude", text: model.state.tasks[0].title, dir: prompts)) ?? ""
    r.check("leading dash is not an option", line.contains("' -n \"quoted\" it'\\''s\n"), line)
    let sink = sinkDir + "/" + (model.state.tasks[0].session ?? "none") + ".bin"
    func received() -> String {
        ((try? String(contentsOfFile: sink, encoding: .utf8)) ?? "").replacingOccurrences(of: "\r", with: "\n")
    }
    await waitFor(10) { received().contains("$(line)") }
    r.check("sink got the command", received().contains(line), received())
    r.check("plain text", plainText("a\u{1B}[31m\u{202E}b") == "a[31mb")

    let again = DashboardModel(controller: c)
    r.check("state read back", again.state.roots == [root] && again.state.hidden == [beta]
            && again.state.pinned == [gamma] && again.state.tasks.count == 1)

    // A tty drops a typed line over about 1024 bytes.
    let big = "it's \"q\" $(touch \(base.path)/pwned) `touch \(base.path)/pwned2`\nback\\slash\n"
        + String(repeating: "\u{e9}", count: 2500)
    // Run the typed line for real, with a fake agent that saves its argument.
    let agent = base.path + "/agent", got = base.path + "/got"
    put(agent, "#!/bin/sh\nprintf '%s' \"$1\" > '\(got)'\n")
    chmod(agent, 0o755)
    let longLine = (try? DashboardModel.handOverCommand(agent: agent, text: big, dir: prompts)) ?? ""
    r.check("long prompt: every typed line stays short",
            !longLine.isEmpty && longLine.utf8.split(separator: 10).allSatisfy { $0.count <= 900 }, "\(longLine.utf8.count) bytes")
    let saved = (try? fm.contentsOfDirectory(atPath: prompts.path)) ?? []
    let dirMode = (try? fm.attributesOfItem(atPath: prompts.path))?[.posixPermissions] as? Int
    let fileMode = saved.first.flatMap { (try? fm.attributesOfItem(atPath: prompts.path + "/" + $0))?[.posixPermissions] as? Int }
    r.check("long prompt: 0600 file in a 0700 folder", saved.count == 1 && dirMode == 0o700 && fileMode == 0o600)
    for shell in ["/bin/zsh", "/bin/bash", "/opt/homebrew/bin/fish"] where fm.isExecutableFile(atPath: shell) {
        try? fm.removeItem(atPath: got)
        let command = (try? DashboardModel.handOverCommand(agent: agent, text: big, dir: prompts)) ?? ""
        _ = await runProcess(shell, ["-c", command], env: gitEnv)
        let arg = (try? String(contentsOfFile: got, encoding: .utf8)) ?? ""
        r.check("long prompt: \(shell) passes it as one argument, unchanged", arg == big, "\(arg.utf8.count) of \(big.utf8.count)")
    }
    r.check("long prompt: nothing in it ran, the files are gone", !fm.fileExists(atPath: base.path + "/pwned")
            && !fm.fileExists(atPath: base.path + "/pwned2")
            && (try? fm.contentsOfDirectory(atPath: prompts.path))?.count == 1)
    let stale = prompts.appendingPathComponent(saved.first ?? "x")
    try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -2 * 86400)], ofItemAtPath: stale.path)
    _ = try? DashboardModel.handOverCommand(agent: agent, text: big, dir: prompts)
    r.check("long prompt: a leftover older than a day is removed", !fm.fileExists(atPath: stale.path))
    // The folder cannot be made: the task is not marked as doing and the error shows.
    let blocked = c.paths.stateDir.appendingPathComponent("prompts")
    try? fm.removeItem(at: blocked)
    put(blocked.path, "")
    model.addTask(big, repo: gamma)
    let longID = model.state.tasks.first { $0.title.utf8.count > 900 }?.id ?? UUID()
    r.check("unwritable prompt: still to do, error shown", !model.handOver(longID, to: agent)
            && model.state.tasks.first { $0.id == longID }?.state == .todo && model.stateError != nil)
    try? fm.removeItem(at: blocked)
    model.deleteTask(longID)

    // Fetches run at most 8 at a time. The fake git only logs and sleeps on fetch.
    let bin = base.appendingPathComponent("bin").path, log = base.path + "/fetch.log"
    try? fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
    put(bin + "/git", "#!/bin/sh\ncase \" $* \" in *\" fetch \"*) echo s >> '\(log)'; sleep 0.5; echo e >> '\(log)';; esac\nexit 0\n")
    chmod(bin + "/git", 0o755)
    var fake = gitEnv
    fake["PATH"] = bin + ":/usr/bin:/bin"
    let many = DashboardModel(controller: c, environment: fake)
    await many.run(.fetch, on: (0..<12).map { "\(base.path)/fake\($0)" })
    var running = 0, peak = 0
    for l in ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n") {
        running += l == "s" ? 1 : -1
        peak = max(peak, running)
    }
    try? fm.removeItem(atPath: log)
    many.repos = Dictionary(uniqueKeysWithValues: ["shown", "hidden"].map { ("\(base.path)/\($0)", model.repos[gamma]!) })
    many.setHidden(["\(base.path)/hidden"], true)
    let round = many.autoFetchRound()
    let second = many.autoFetchRound()
    await round?.value
    let fetched = ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0 == "s" }.count
    r.check("auto fetch: hidden repos skipped, no second round while one runs", round != nil && second == nil && fetched == 1, "\(fetched)")
    many.setHidden(["\(base.path)/hidden"], false)
    r.check("fetch: several at a time, never more than 8", peak > 1 && peak <= 8 && many.busy.isEmpty, "peak \(peak)")

    let file = c.paths.stateDir.appendingPathComponent("projects.json")
    put(file.path, "{ nope")
    await runDashboardAgents(r, c, model, folder: gamma)

    let broken = DashboardModel(controller: c)
    r.check("corrupt state says so", broken.stateError != nil && broken.state.roots.isEmpty)

    print("dashboard: \(r.passed) passed, \(r.failed) failed")
    return r.failed == 0 ? 0 : 1
}

/// Working inside the Dashboard, and what it says about agents in and outside Bratty.
@MainActor
private func runDashboardAgents(_ r: Report, _ c: BrattyController, _ model: DashboardModel, folder: String) async {
    func settle() async {
        c.dashboardWindow?.contentView?.layoutSubtreeIfNeeded()
        await sleepMs(80)
    }
    r.section = "dashboard terminals"
    model.page = .projects
    await settle()
    let before = c.model.workspaces.count
    let ws = model.open(folder, agent: nil)
    await settle()
    let surface = ws?.panes.first?.surface
    r.check("opening a project stays in the Dashboard", model.page == .terminals && c.model.workspaces.count == before + 1
            && c.stageWindow === c.dashboardWindow && surface?.window === c.dashboardWindow)
    r.check("the main window keeps the workspace", c.model.selected === ws && c.model.workspaces.contains { $0 === ws })
    r.check("the terminal has the keyboard there", c.dashboardWindow?.firstResponder === surface)
    r.check("it fills the page", (surface?.frame.width ?? 0) > 500 && (surface?.frame.height ?? 0) > 400, "\(surface?.frame ?? .zero)")
    if let first = c.model.workspaces.first(where: { $0 !== ws }) {
        c.select(first)
        model.show(first)
        await settle()
        r.check("another workspace, same window", first.panes.first?.surface.window === c.dashboardWindow && surface?.window == nil)
    }
    if let ws { c.select(ws) }
    c.toggleSidePanel()
    await settle()
    r.check("the right sidebar opens beside it", c.sidePanel?.window === c.dashboardWindow && (surface?.frame.width ?? 0) < (c.dashboardStage?.frame.width ?? 0) - 200)
    c.toggleSidePanel()
    model.page = .overview
    await settle()
    r.check("leaving the page gives the terminal back", surface?.window === c.window && c.root.content.superview === c.root)
    model.page = .terminals
    await settle()
    c.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
    r.check("the main window takes it when used", surface?.window === c.window && c.window.firstResponder === surface)
    model.page = .overview
    await settle()

    r.section = "dashboard agents"
    guard let root = c.paths.piRoots[.omp] else { return r.check("BRATTY_OMP_SESSIONS is set", false) }
    let id = "01a2c159-ba09-74cc-9173-4995a55e8f08", now = ISO8601DateFormatter().string(from: Date())
    let dir = root.appendingPathComponent("-gamma")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("2026-12-29T10-30-12-745Z_\(id).jsonl")
    let tasks = #"[{"content":"look","status":"completed"},{"content":"fix it","status":"in_progress"},{"content":"test","status":"pending"}]"#
    try? ([#"{"type":"session","id":"\#(id)","timestamp":"\#(now)","cwd":"\#(folder)","title":"Fix gamma"}"#,
           #"{"type":"message","id":"a","timestamp":"\#(now)","message":{"role":"user","attribution":"user","content":[{"type":"text","text":"go"}]}}"#,
           #"{"type":"message","id":"b","timestamp":"\#(now)","message":{"role":"assistant","model":"m","content":[{"type":"toolCall","id":"t","name":"todo","arguments":{}}],"stopReason":"toolUse","usage":{"input":10,"output":5,"cacheRead":40,"cacheWrite":1}}}"#,
           #"{"type":"message","id":"c","timestamp":"\#(now)","message":{"role":"toolResult","toolCallId":"t","toolName":"todo","content":[],"details":{"phases":[{"name":"Work","tasks":\#(tasks)}]}}}"#,
    ].joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    await c.history.refresh()
    await model.refreshAgents()
    let row = model.live.first { $0.agent == "omp" }
    r.check("an omp outside Bratty is there, working", row?.paneID == nil && row?.state == .working && row?.project == "gamma", "\(String(describing: row))")
    r.check("with its title and to-dos", row?.title == "Fix gamma" && row?.todos.map(\.text) == ["look", "fix it", "test"] && row?.todos.first?.phase == "Work")
    r.check("open tasks are counted", model.activeTaskCount == 2, "\(model.activeTaskCount)")
    r.check("its session is in the list", model.sessions.contains { $0.id == id && $0.agent == .omp && $0.turnCount == 1 })
    await model.loadUsage()
    let used = model.usage?.days.filter { $0.agent == "omp" } ?? []
    r.check("its tokens count", used.reduce(0) { $0 + $1.tokens } == 16 && used.reduce(0) { $0 + $1.turns } == 1, "\(used)")
    try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)
    await model.refreshAgents()
    r.check("silent for long: no longer active", !model.live.contains { $0.agent == "omp" })
    await runDashboardTitles(r, c, model)
}

/// Working agents change their title and state for hours. The Dashboard shows both, so a change may
/// redraw the agent rows, never the figures and lists over all repos, usage and sessions. Once the
/// window is closed, those pages are not drawn at all.
@MainActor
private func runDashboardTitles(_ report: Report, _ controller: BrattyController, _ model: DashboardModel) async {
    report.section = "dashboard titles"
    let (repos, usage) = (model.repos, model.usage)
    defer { model.repos = repos; model.usage = usage; model.sampleSessions = nil }
    let paths = (0..<60).map { "/w/titles/repo\($0)" }
    model.repos = Dictionary(uniqueKeysWithValues: paths.map {
        ($0, RepoStatus(path: $0, name: ($0 as NSString).lastPathComponent, group: "g", branch: "main"))
    })
    model.usage = UsageReport(days: (0..<700).map {
        UsageDay(day: "2026-12-\(10 + $0 % 20)", agent: "claude", cwd: paths[$0 % 60] + "/sub", model: "m", input: 1, turns: 1)
    })
    model.sampleSessions = (0..<3000).map {
        SessionRecord(id: "titles-\($0)", projectDirectory: "", path: URL(fileURLWithPath: "/tmp/titles"), cwd: paths[$0 % 60],
                      customTitle: "t", aiTitle: nil, summary: nil, firstPrompt: nil, createdAt: nil,
                      updatedAt: Date(timeIntervalSinceNow: Double(-$0) * 600), turnCount: 1, fileSize: 1, gitBranch: nil,
                      isMissing: false, isHidden: false, archivedAt: nil)
    }
    let pane = controller.newWorkspace(cwd: "/tmp", select: false).panes[0]
    defer { controller.closePane(pane) }
    for event in ["SessionStart", "UserPromptSubmit"] {
        guard let hook = try? HookEvent(paneID: pane.id, payload: ["hook_event_name": event, "session_id": "titles", "prompt": "go"])
        else { return report.check("the hook event parses", false) }
        controller.handleHook(hook)
    }
    func mainCPU() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
        return Double(time.tv_sec) * 1000 + Double(time.tv_nsec) / 1e6
    }
    for page in [DashboardPage.overview, .activity] {
        model.page = page
        await sleepMs(600)
        let start = mainCPU(), rounds = 20
        for round in 0..<rounds {
            pane.title = "step \(round)"
            controller.dashboardWindow?.contentView?.layoutSubtreeIfNeeded()
            await sleepMs(20)
        }
        let each = (mainCPU() - start) / Double(rounds)
        report.check("a title change is cheap on \(page)", each < 15 * ciSlow, String(format: "%.1f ms", each))
        report.check("and the row shows it on \(page)", model.live.first { $0.paneID == pane.id }?.title == "step \(rounds - 1)")
    }

    func scrollViews() async -> Set<NSView> {
        await sleepMs(500)
        var views = controller.dashboardWindow?.contentView.map { [$0] } ?? [], found: Set<NSView> = []
        while let view = views.popLast() {
            if view is NSScrollView { found.insert(view) }
            views += view.subviews
        }
        return found
    }
    // Agents holds unsaved file text in its views, so those must survive; the sidebar may go.
    for page in [DashboardPage.overview, .activity, .agents] {
        model.page = page
        let open = await scrollViews()
        controller.dashboardWindow?.close()
        if page == .overview { report.check("closing the window is noticed", model.closed) }
        // Headless, the window is never shown again, and AppKit reports only its first close.
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: controller.dashboardWindow)
        let closed = await scrollViews()
        controller.openDashboard()
        let again = await scrollViews()
        let kept = open.intersection(again).count
        if page == .agents {
            report.check("closing keeps the views of the Agents page, which hold unsaved text", open.count > 1 && kept >= open.count - 1,
                         "\(kept) of \(open.count) kept")
        } else {
            report.check("a closed Dashboard does not draw \(page)", !open.isEmpty && closed.isEmpty, "open \(open.count), closed \(closed.count)")
        }
        report.check("opened again: \(page) is back", again.count == open.count && model.page == page)
    }
    model.page = .overview
}

@MainActor
func runDashboardShots(_ dir: URL) async -> Int32 {
    let fm = FileManager.default
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let c = makeController()
    let now = Date()
    func ago(_ h: Double) -> Date { now.addingTimeInterval(-h * 3600) }
    let empty = DashboardModel(controller: c)
    empty.sampleSessions = []
    empty.sampleLive = []
    empty.usage = .init()

    // Made-up rows, plus one real repo below a made-up home so the detail pane has changes and a diff.
    let m = DashboardModel(controller: c)
    let base = fm.temporaryDirectory.appendingPathComponent("bratty-shots-" + UUID().uuidString).resolvingSymlinksInPath()
    defer { try? fm.removeItem(at: base) }
    DashPath.home = base.path
    let root = base.appendingPathComponent("Code").path
    let lantern = root + "/apps/lantern"
    try? fm.createDirectory(atPath: lantern + "/Sources", withIntermediateDirectories: true)
    var gitEnv = ProcessInfo.processInfo.environment
    gitEnv["HOME"] = base.path
    gitEnv["GIT_CONFIG_GLOBAL"] = "/dev/null"
    gitEnv["GIT_CONFIG_NOSYSTEM"] = "1"
    func git(_ args: String...) async {
        _ = await runProcess("/usr/bin/git", ["-C", lantern, "-c", "user.name=Sam", "-c", "user.email=sam@example.com"] + args, env: gitEnv)
    }
    func put(_ file: String, _ text: String) { try? text.write(toFile: lantern + "/" + file, atomically: true, encoding: .utf8) }
    let before = "func sync() async {\n    for attempt in 1...3 {\n        if await push() { return }\n    }\n}\n"
    await git("init", "-b", "main")
    put("Sources/Sync.swift", before)
    put("README.md", "# lantern\n")
    await git("add", "-A")
    await git("commit", "-m", "Retry a failed sync three times")
    put("Sources/Sync.swift", before.replacingOccurrences(of: "1...3 {", with: "1...5 {\n        await backOff(attempt)"))
    put("README.md", "# lantern\n\nKeeps notes in sync.\n")
    put("Sources/BackOff.swift", "func backOff(_ attempt: Int) async {}\n")
    await m.addRoot(URL(fileURLWithPath: root))
    func repo(_ group: String, _ name: String, _ branch: String, ahead: Int = 0, behind: Int = 0, changed: Int = 0, age: Double) -> RepoStatus {
        RepoStatus(path: "\(root)/\(group)/\(name)", name: name, group: group, branch: branch, upstream: "origin/\(branch)",
                   ahead: ahead, behind: behind, modified: changed,
                   lastCommit: RepoCommit(hash: name, subject: "Tidy up \(name)", author: "Sam", date: ago(age)))
    }
    let repos = [repo("apps", "lantern", "main", changed: 3, age: 2), repo("apps", "orchard-mobile", "feature/offline-sync", ahead: 2, age: 26),
                 repo("apps", "paper-trail", "main", behind: 4, age: 80), repo("libs", "kettle", "main", ahead: 1, behind: 2, age: 200),
                 repo("libs", "moss-ui", "release/2.0", changed: 12, age: 130), repo("libs", "quill", "main", age: 700),
                 repo("tools", "beacon", "main", age: 5), repo("tools", "harbor-scripts", "main", age: 1500)]
    let fill = {
        m.repos = Dictionary(uniqueKeysWithValues: repos.map { ($0.path, $0) })
    }
    fill()
    m.sampleLive = [
        LiveRow(id: "1", paneID: "1", agent: "claude", project: "lantern", title: "Fix the sync retry loop", doing: "Allow running the database migration?", since: ago(0.1), context: 84_000, state: .needsYou,
                todos: [.init(id: "1", text: "Find why a failed sync is not retried", status: "completed"), .init(id: "2", text: "Run the database migration", status: "in_progress"),
                        .init(id: "3", text: "Add a test for the retry", status: "pending")]),
        LiveRow(id: "2", paneID: "2", agent: "codex", project: "moss-ui", doing: "Editing Button.swift", since: ago(0.3), context: 41_000, state: .working),
        LiveRow(id: "3", agent: "omp", project: "beacon", title: "Release checklist", doing: "Running tests", since: ago(1.2), context: 162_000, state: .working,
                todos: [.init(id: "1", text: "Read the changelog", status: "completed", phase: "Research"), .init(id: "2", text: "Bump the version", status: "in_progress", phase: "Implement"),
                        .init(id: "3", text: "Run every test", status: "pending", phase: "Verify")],
                side: [.init(id: "s", kind: .subagent, title: "Reviewer", since: ago(0.1))]),
        LiveRow(id: "4", paneID: "4", agent: "pi", project: "quill", doing: "Finished", since: ago(3), state: .done),
    ]
    let titles = ["Fix the sync retry loop", "Add dark mode to settings", "Write release notes", "Profile slow launch",
                  "Move build to Swift 6", "Review the importer"]
    m.sampleSessions = titles.enumerated().map { i, t in
        var s = SessionRecord(id: "s\(i)", projectDirectory: "", path: URL(fileURLWithPath: "/tmp/s\(i)"),
                              cwd: repos[i].path, customTitle: t, aiTitle: nil, summary: nil, firstPrompt: nil,
                              createdAt: ago(Double(i) * 9 + 1), updatedAt: ago(Double(i) * 9 + 0.5), turnCount: 4 + i * 7,
                              fileSize: 1, gitBranch: repos[i].branch, isMissing: false, isHidden: false, archivedAt: nil)
        s.agent = i % 3 == 1 ? .codex : .claude
        return s
    }
    let day = DateFormatter()
    day.dateFormat = "yyyy-MM-dd"
    m.usage = UsageReport(days: (0..<14).flatMap { back -> [UsageDay] in
        ["claude", "codex", "omp"].map { agent in
            UsageDay(day: day.string(from: ago(Double(back) * 24)), agent: agent, cwd: repos[back % 8].path,
                     model: agent == "claude" ? (back % 3 == 0 ? "claude-haiku-5" : "claude-opus-5") : "gpt-6-codex",
                     output: (agent == "claude" ? 90_000 : 30_000) + (back * 37 % 11) * 14_000, turns: 20 + back * 3 % 17,
                     sessions: ["\(agent)\(back)a", "\(agent)\(back)b"])
        }
    })
    m.addTask("Ship the offline sync", repo: repos[1].path)
    m.addTask("Upgrade the charting library and check the colors", repo: repos[4].path)
    m.addTask("Think about a plugin format", repo: nil)
    m.addTask("Fix flaky login test", repo: repos[0].path)
    m.move(m.state.tasks[3].id, to: .doing)
    m.update(m.state.tasks[3].id) { $0.session = "2" }
    m.addTask("Delete old feature flags", repo: repos[6].path)
    m.move(m.state.tasks[4].id, to: .done)

    func shot(_ model: DashboardModel, _ name: String, _ size: NSSize = NSSize(width: 1320, height: 860)) async {
        for dark in [false, true] {
            let v = NSHostingView(rootView: DashboardRootView(model: model).frame(width: size.width, height: size.height))
            v.frame = NSRect(origin: .zero, size: size)
            let w = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                             styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            w.contentView = v
            await sleepMs(250)
            // The view's first scan finds no repo below the demo root and empties the list.
            if model === m { fill() }
            await sleepMs(900)
            v.layoutSubtreeIfNeeded()
            if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.effectiveAppearance.performAsCurrentDrawingAppearance { v.cacheDisplay(in: v.bounds, to: rep) }
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            }
            w.contentView = nil
            w.close()
        }
    }
    for page in [DashboardPage.overview, .projects, .activity, .tasks, .agents] {
        m.page = page
        await shot(m, page.rawValue)
    }
    m.page = .overview
    await shot(m, "overview-narrow", NSSize(width: 1000, height: 640))
    m.page = .tasks
    await shot(m, "tasks-narrow", NSSize(width: 1000, height: 640))
    m.page = .projects
    m.focused = lantern
    await shot(m, "projects-detail")
    m.message = "Back off between sync attempts"
    await shot(m, "projects-detail-narrow", NSSize(width: 1000, height: 640))
    m.focused = nil
    m.checked = [repos[0].path, repos[2].path, repos[3].path]
    m.failures[repos[3].path] = "Pull failed: fatal: Not possible to fast-forward, aborting."
    await shot(m, "projects-bulk")
    empty.page = .projects
    await shot(empty, "first-run")
    empty.page = .overview
    await shot(empty, "overview-empty", NSSize(width: 1000, height: 640))
    empty.page = .tasks
    await shot(empty, "tasks-empty")
    DashPath.home = NSHomeDirectory()
    print("dashboard shots: \(dir.path)")
    return 0
}
