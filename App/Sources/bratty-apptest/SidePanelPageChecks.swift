import AppKit
import BrattyProjects
import BrattyTerminal
import BrattyWorkspace
@testable import BrattyUI

/// A repository with an upstream, one staged, one unstaged and one untracked file, a TODO.md,
/// a task and an agent's own to-do list. Everything under a temp folder.
struct PanelFixture {
    var repo: URL
    var transcript: URL

    static func git(_ repo: URL, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", repo.path, "-c", "user.name=T", "-c", "user.email=t@example.com",
                       "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    static func make(_ stateDir: URL) throws -> PanelFixture {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("panel-\(getpid())").resolvingSymlinksInPath()
        let repo = base.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        func write(_ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: repo.appendingPathComponent(name))
        }
        try write("Sources/Server.swift", "import Foundation\n\nlet port = 8080\nlet host = \"localhost\"\n\nfunc start() {\n    print(\"listening\")\n}\n")
        try write("README.md", "# app\n")
        try write("TODO.md", "# Todo\n\n- [ ] Write the health check\n- [ ] Cut the 1.2 release notes\n- [x] Pick a port\n")
        git(repo, ["init", "-q", "-b", "main"])
        git(repo, ["add", "-A"])
        git(repo, ["commit", "-qm", "First version"])
        git(repo, ["remote", "add", "origin", base.appendingPathComponent("none.git").path])
        git(repo, ["update-ref", "refs/remotes/origin/main", "HEAD"])
        git(repo, ["branch", "-q", "-u", "origin/main"])
        try write("README.md", "# app\n\nRuns on port 9090.\n")
        git(repo, ["commit", "-qam", "Say which port it uses"])
        try write("Sources/Server.swift", "import Foundation\n\nlet port = 9090\nlet host = \"0.0.0.0\"\nlet backlog = 64\n\nfunc start() {\n    print(\"listening on \\(host):\\(port)\")\n}\n")
        try write("README.md", "# app\n\nRuns on port 9090.\n\nSee TODO.md.\n")
        git(repo, ["add", "README.md"])
        try write("Sources/Health.swift", "func health() -> String {\n    \"ok\"\n}\n")

        let transcript = base.appendingPathComponent("session.jsonl")
        let todos = #"[{"content":"Read the server code","status":"completed"},{"content":"Move the port to config","status":"in_progress"},{"content":"Add a test for start()","status":"pending"}]"#
        let line = #"{"type":"assistant","uuid":"a1","sessionId":"s1","timestamp":"2026-12-22T10:00:00.000Z","message":{"id":"m1","role":"assistant","model":"claude","content":[{"type":"tool_use","id":"t1","name":"TodoWrite","input":{"todos":TODOS}}]}}"#
        try Data((line.replacingOccurrences(of: "TODOS", with: todos) + "\n").utf8).write(to: transcript)

        let store = ProjectStore(file: stateDir.appendingPathComponent("projects.json"))
        var state = try store.load()
        state.tasks.append(ProjectTask(repo: repo.path, title: "Ship the health endpoint"))
        state.tasks.append(ProjectTask(repo: "/elsewhere", title: "Another project's task"))
        try store.save(state)
        return PanelFixture(repo: repo, transcript: transcript)
    }
}

/// The Changes and Board pages on the fixture, through the panel.
@MainActor
func checkPanelPages(_ r: Report, _ c: BrattyController, _ fx: PanelFixture) async {
    r.section = "changes"
    guard let panel = c.sidePanel else { return r.check("the sidebar is there", false) }
    panel.change { $0.open(.changes) }
    guard let changes = (panel.pages[.changes] as? ChangesPage)?.model else { return r.check("the Changes page is registered", false) }
    _ = await waitFor(8) { changes.phase == .ready }
    r.check("branch and upstream", changes.range?.branch == "main" && changes.range?.upstream == "origin/main", "\(String(describing: changes.range))")
    r.check("one commit since the upstream, three files",
            changes.range?.commits.count == 1 && changes.files.map(\.path) == ["README.md", "Sources/Health.swift", "Sources/Server.swift"],
            "\(changes.files.map(\.path))")
    guard changes.files.count == 3 else { return }
    let server = changes.files[2]
    r.check("counts per file", server.added == 4 && server.removed == 3, "+\(server.added ?? -1) -\(server.removed ?? -1)")
    await changes.toggle(server)
    let lines = changes.diffs[server.path]?.hunks.flatMap(\.lines) ?? []
    r.check("an opened file has numbered lines", lines.contains { $0.kind == .added && $0.new == 3 && $0.text == "let port = 9090" })
    let pairs = DiffPair.pairs(lines)
    r.check("side by side pairs old and new", pairs.contains { $0.left?.text == "let port = 8080" && $0.right?.text == "let port = 9090" })
    await changes.toggleStage(server)
    r.check("a file is staged", changes.files.last?.staged == true && changes.files.last?.unstaged == false)
    await changes.toggleStage(changes.files[2])
    r.check("and unstaged", changes.files.last?.staged == false)
    changes.confirm = { _, _ in false }
    await changes.discard(changes.files[2])
    r.check("discard asks first: no leaves the file", changes.files.count == 3 && changes.backup == nil)
    let health = changes.files[1]
    changes.confirm = { _, _ in true }
    await changes.discard(health)
    let copy = changes.backup?.appendingPathComponent("Sources/Health.swift").path ?? ""
    r.check("discard removes it and names the backup", changes.files.count == 2 && FileManager.default.fileExists(atPath: copy), copy)
    changes.message = "  "
    r.check("no commit without a message", !changes.canCommit)
    changes.message = "Note the TODO file"
    await changes.commit()
    r.check("commit takes what is staged", changes.range?.commits.count == 2 && changes.message.isEmpty, changes.error ?? "")
    changes.show(directory: fx.repo.path, ssh: "me@host")
    r.check("an ssh pane gets one calm line", changes.phase == .ssh("me@host"))
    changes.show(directory: fx.repo.path, ssh: nil)
    await changes.reload()

    r.section = "board"
    panel.change { $0.open(.board) }
    guard let board = (panel.pages[.board] as? BoardPage)?.model else { return r.check("the Board page is registered", false) }
    board.sessions = { [BoardSession(id: "s1", name: "Claude: port config", transcript: fx.transcript.path, agent: "claude")] }
    // The page's own reload may overtake this one; the newest wins.
    for _ in 0..<20 where !board.groups.contains(where: { $0.title == "Claude: port config" }) {
        await board.reload()
        await sleepMs(50)
    }
    r.check("by source: tasks, the agent's list, the file",
            board.groups.map(\.title) == ["Your tasks", "Claude: port config", "TODO.md"]
                && board.groups.map(\.items.count) == [1, 2, 2], "\(board.groups.map { ($0.title, $0.items.count) })")
    board.filter = "release"
    r.check("filter", board.groups.flatMap(\.items).map(\.title) == ["Cut the 1.2 release notes"])
    board.filter = ""
    func item(_ title: String) -> BoardItem? { board.items.first { $0.title == title } }
    guard let file = item("Write the health check"), let task = item("Ship the health endpoint") else { return r.check("items", false) }
    r.check("an agent's item cannot be ticked", item("Move the port to config")?.editable == false)
    await board.tick(file)
    let todo = (try? String(contentsOf: fx.repo.appendingPathComponent("TODO.md"), encoding: .utf8)) ?? ""
    r.check("ticking writes the file", todo.contains("- [x] Write the health check") && item("Write the health check") == nil)
    board.beginEdit(task)
    board.editText = "Ship /health"
    await board.commitEdit()
    r.check("editing a task", item("Ship /health") != nil, board.error ?? "")
    board.draft = "Tag the release"
    await board.add()
    r.check("adding a task", item("Tag the release") != nil && board.draft.isEmpty, board.error ?? "")
}

/// Pictures of Files, Changes and Board at 300, 420 and 640, dark, and Changes and Board light.
@MainActor
func shootPanel(_ c: BrattyController, _ fx: PanelFixture, _ dir: URL) async {
    guard let panel = c.sidePanel, let frame = c.window.contentView?.superview else { return }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    c.window.appearance = NSAppearance(named: .darkAqua)
    panel.setWidth(420)
    for theme in ["Bratty Graphite", "Rose Pine Moon", "Nord"] {
        try? BrattyConfigFile().set("theme", [theme])
        c.reloadTerminalConfig()
        await sleepMs(900)
        for kind in SidePanelKind.allCases {
            panel.change { $0.open(kind) }
            if kind == .changes, let m = (panel.pages[.changes] as? ChangesPage)?.model {
                await m.reload()
                if let f = m.files.first(where: { $0.path.hasSuffix("Server.swift") }), !m.open.contains(f.path) { await m.toggle(f) }
            }
            c.root.needsLayout = true
            c.root.layoutSubtreeIfNeeded()
            await sleepMs(1500)
            guard let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { continue }
            frame.effectiveAppearance.performAsCurrentDrawingAppearance { frame.cacheDisplay(in: frame.bounds, to: rep) }
            let name = "\(theme.replacingOccurrences(of: " ", with: "-"))-\(kind.rawValue).png"
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name))
        }
    }
}
