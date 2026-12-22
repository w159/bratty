import AppKit
import BrattyInspect
import BrattyTokens
@testable import BrattyUI
import BrattyWorkspace
import SwiftUI

// The sidebar's Steps, Session info and Terminals pages: made-up data, and the real reader on
// fixture sessions of all four agents.
// --inspector runs the checks, --inspector-shots D writes every page at 340 and 560, dark and light.

@MainActor
private func sampleModel(steps: Int = 12) -> InspectorModel {
    let m = InspectorModel()
    m.state = .ready
    let now = Date()
    m.steps = (0..<steps).map { i in
        let kind: StepItem.Kind = [.script, .thought, .command, .file][i % 4]
        let title = ["Ran a script", "Thought", "Ran cd ~/.bun/install/global/node_modules", "Read"][i % 4]
        return StepItem(id: "\(i)", kind: kind, title: title,
                        detail: "const r = await tools.bash({command: `ls -a . plugins`}) and a longer tail",
                        duration: i % 4 == 1 ? nil : [0.249, 92, 1.1, 0.352][i % 4], input: "ls -a", output: "README.md", turn: i)
    }
    var info = SessionInfo()
    info.agent = "Claude Code"
    info.sessionID = "01a29aa8-eb89-7346-b7f8-31fa4ba7c3fd"
    info.model = "claude-sonnet-5-6, medium"
    info.provider = "Anthropic"
    info.location = "/Users/sam/projects/lantern"
    info.started = now.addingTimeInterval(-600)
    info.conversations = [.init(id: "main", name: "Main - 1", model: "claude-sonnet-5-6", state: "idle", lastActivity: now)]
    info.folder = "/Users/sam/.claude/projects/-Users-sam-projects-lantern"
    info.files = [.init(name: "01a29aa8.jsonl", bytes: 938_000), .init(name: "agent-1.jsonl", bytes: 32_800)]
    info.usage = [.init(model: "claude-sonnet-5-6", input: 48, output: 28_900, cacheRead: 2_100_000, cacheWrite: 143_200, cost: 0.8605)]
    info.processes = [.init(pid: 25389, name: "claude", uptime: 248, cpu: 3, memory: 412_000_000)]
    info.requests = (1...22).map { .init(input: min($0 * 9_000, 143_000), cached: min(max($0 - 1, 0) * 9_000, 140_000)) }
    var at = 0.0
    let spans = (0..<18).map { i -> SessionInfo.Span in
        let model = i % 4 == 0
        let d = model ? Double(5 + i) : 0.1
        defer { at += d }
        return .init(id: "\(i)", name: model ? "claude-sonnet-5-6" : "bash", start: at, duration: d, isModel: model, depth: i % 4 > 1 ? 1 : 0)
    }
    info.runs = [.init(id: "1", prompt: "User: yes", summary: "17:15:21, 2m 32s, $0.5775", spans: spans)]
    info.systemSections = [("identity", 400), ("skills", 4_800), ("project_context", 12), ("/Users/sam/projects/lantern/CLAUDE.md", 3_100)]
        .map { .init(name: $0.0, tokens: $0.1, text: "You are a careful agent.") }
    info.tools = [("read", 152), ("write", 88), ("edit", 276), ("bash", 119)].map { .init(name: $0.0, tokens: $0.1, text: "{}") }
    info.messages = (0..<48).map { i in
        let role = ["System", "User", "Assistant", "Tool results"][i % 4]
        return .init(role: role, tool: i % 4 > 1 ? "bash" : "", tokens: [6_300, 75, 355, 2_400][i % 4])
    }
    info.lastRequest = .init(started: now, model: "claude-sonnet-5-6", input: 143_166, cacheRead: 141_601, cacheWrite: 1_563, output: 920)
    info.todos = [.init(id: "1", title: "Write the inspector pages", state: "in_progress"), .init(id: "2", title: "Add tests", state: "pending")]
    info.branch = "main"
    info.version = "2.1.14"
    info.liveTasks = [.init(id: "1", title: "npm test --watch", state: "running")]
    info.shells = info.liveTasks
    info.documents = ["claude.agent", "claude.usage", "claude.todos", "Conversation record"]
        .map { .init(id: $0, title: $0, json: "{\"model\":\"sonnet\"}") }
    info.entries = (1...max(steps, 1)).map { .init(id: "\($0)", title: "#\($0) assistant", kind: "assistant", json: "{\"n\":\($0)}") }
    m.info = info
    return m
}

@MainActor
private func sampleTerminals() -> TerminalsModel {
    let m = TerminalsModel()
    m.state = .ready
    let since = Date().addingTimeInterval(-754)
    func process(_ id: String, _ kind: TerminalNode.Kind, _ title: String, cpu: Double, _ mb: Int, port: Int? = nil) -> TerminalNode {
        TerminalNode(id: id, kind: kind, title: title, since: since, cpu: cpu, memory: mb * 1_000_000, port: port,
                     target: .process(pid: 1, started: since))
    }
    let tmux = TmuxStatus.parse(sampleTmux("|"), separator: "|")
    let box = SSHDestination(destination: "sam@devbox")
    m.roots = TerminalTree.roots(
        panes: [.init(id: "p1", title: "claude: lantern", state: "Working", agentRows: [
            TerminalNode(id: "a1", kind: .subagent, title: "explorer: find the sync code", state: "Running", since: since, target: .pane("p1")),
            TerminalNode(id: "s1", kind: .shell, title: "npm test --watch", state: "Running", since: since, target: .pane("p1")),
        ]), .init(id: "p2", title: "~/projects/lantern", state: "Idle")],
        tmux: [("/private/tmp/tmux-501/default", tmux)],
        remote: [(box, TerminalRemote(asked: since, panes: tmux)),
                 (SSHDestination(destination: "ci"), TerminalRemote(asked: since, problem: TerminalTree.remoteProblem(
                    status: 255, output: "Permission denied", host: "ci") ?? ""))])
    // Processes are read from this Mac, so these rows are written by hand.
    m.roots[0].children[0].children += [
        process("d1", .server, "node vite --host", cpu: 1, 120, port: 5173),
        process("c1", .process, "claude --resume 01a29aa8", cpu: 12, 412),
    ]
    return m
}

private func sampleTmux(_ s: String) -> String {
    [["900", "$1", "@1", "%1", "0", "", "0", "1", "1", "1", "npm", "build", "watch", "npm run watch"],
     ["900", "$1", "@2", "%2", "0", "", "0", "1", "0", "0", "zsh", "build", "shell", "zsh"],
     ["900", "$1", "@2", "%3", "1", "2", "0", "1", "0", "0", "make", "build", "shell", "make"]]
        .map { $0.map { s + $0 }.joined() }.joined(separator: "\n")
}

/// One small session of each agent: a prompt, a tool call and its result.
private func fixture(_ agent: InspectAgent, _ dir: URL) throws -> URL {
    func at(_ s: Int) -> String { String(format: "2026-01-02T03:04:%02d.000Z", s) }
    let lines: [[String: Any]]
    let usage: [String: Any] = ["input_tokens": 10, "output_tokens": 100, "cache_read_input_tokens": 1000,
                                "cache_creation_input_tokens": 200]
    switch agent {
    case .claude:
        lines = [
            ["type": "user", "timestamp": at(1), "sessionId": "abc", "cwd": "/w", "version": "2.1.14",
             "message": ["role": "user", "content": "Fix the sync"]],
            ["type": "assistant", "timestamp": at(3), "message": ["id": "m1", "role": "assistant", "model": "claude-sonnet-5-6",
             "content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "ls -a"]]], "usage": usage]],
            ["type": "user", "timestamp": at(4), "message": ["role": "user", "content": [
                ["type": "tool_result", "tool_use_id": "t1", "content": "README.md"]]]],
        ]
    case .codex:
        func item(_ type: String, _ payload: [String: Any], _ s: Int) -> [String: Any] {
            ["type": type, "timestamp": at(s), "payload": payload]
        }
        lines = [
            item("session_meta", ["id": "p1", "cwd": "/w", "cli_version": "0.90.0"], 0),
            item("turn_context", ["model": "gpt-5.4"], 1),
            item("event_msg", ["type": "user_message", "message": "Fix the sync"], 1),
            item("response_item", ["type": "function_call", "name": "shell", "call_id": "c1",
                                   "arguments": #"{"command":["ls","-a"]}"#], 3),
            item("response_item", ["type": "function_call_output", "call_id": "c1", "output": "README.md"], 4),
        ]
    case .pi, .omp:
        func msg(_ id: String, _ s: Int, _ m: [String: Any]) -> [String: Any] {
            ["type": "message", "id": id, "timestamp": at(s), "message": m]
        }
        lines = [
            ["type": "session", "id": "pi1", "cwd": "/w", "timestamp": at(0)],
            msg("b", 1, ["role": "user", "content": [["type": "text", "text": "Fix the sync"]]]),
            msg("c", 2, ["role": "assistant", "model": "claude-sonnet-5-6", "stopReason": "toolUse",
                         "content": [["type": "toolCall", "id": "t", "name": "bash", "arguments": ["command": "ls -a"]]],
                         "usage": ["input": 1, "output": 2, "cacheRead": 3, "cacheWrite": 4, "cost": ["total": 0.5]]]),
            msg("d", 3, ["role": "toolResult", "toolCallId": "t", "toolName": "bash",
                         "content": [["type": "text", "text": "README.md"]]]),
        ]
    }
    let url = dir.appendingPathComponent("\(agent.rawValue).jsonl")
    try Data(lines.map { String(decoding: (try? JSONSerialization.data(withJSONObject: $0)) ?? Data(), as: UTF8.self) + "\n" }
        .joined().utf8).write(to: url)
    return url
}

@MainActor
private func checkAdapters(_ r: Report) async {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-inspector-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    for agent in [InspectAgent.claude, .codex, .pi, .omp] {
        let model = InspectorModel()
        guard let file = try? fixture(agent, dir) else { r.check("\(agent.rawValue) fixture", false); continue }
        await InspectorAdapter.read(file: file, agent: agent, into: model)
        let info = model.info, name = agent.rawValue
        r.check("\(name): the reader fills the pages", model.state == .ready && !info.entries.isEmpty && info.runs.count == 1,
                "\(info.entries.count) entries, \(info.runs.count) runs")
        r.check("\(name): a step knows its turn", model.steps.first?.turn == 0 && model.steps.first?.kind == .command,
                "\(model.steps.map { "\($0.kind) \($0.turn ?? -1)" })")
        r.check("\(name): documents come from the session", info.documents.map(\.title).contains("\(name).agent"),
                "\(info.documents.map(\.title))")
        if agent == .claude || agent == .codex { r.check("\(name): the agent's version is read", !info.version.isEmpty) }
        for tab in SessionInfoTab.allCases {
            _ = await render(SessionInfoView(model: model, tab: tab), width: 340, height: 700, dark: true, to: nil)
        }
    }
    let screen = ["> Fix the sync", "", "\u{23FA} Done.", "", "> Now add a test", "", "\u{23FA} Added."]
    let prompts = ["Fix the sync", "Now add a test"]
    r.check("jump finds the row of a turn's prompt", InspectorAdapter.row(of: 1, prompts: prompts, screen: screen) == 4,
            "\(String(describing: InspectorAdapter.row(of: 1, prompts: prompts, screen: screen)))")
    r.check("jump finds nothing for a turn that scrolled away",
            InspectorAdapter.row(of: 0, prompts: prompts, screen: Array(screen.dropFirst(3))) == nil)
}

@MainActor
private func checkTerminals(_ r: Report) {
    let model = sampleTerminals()
    let all = TerminalsView.flatten(model.roots, closed: []).map(\.0)
    r.check("panes, local tmux and each ssh host have their own group",
            model.roots.map(\.title) == ["Panes", "tmux on this Mac", "tmux on sam@devbox", "tmux on ci"],
            "\(model.roots.map(\.title))")
    r.check("a host that cannot be asked says so in one line",
            model.roots.last?.children.map(\.kind) == [.note])
    let windows = model.roots[1].children.first?.children ?? []
    r.check("sessions hold windows, a split window holds its panes",
            windows.map(\.title) == ["watch", "shell"] && windows.map(\.children.count) == [0, 2])
    r.check("a session opens, renames and ends; a tmux pane does not rename",
            TerminalsModel.standard(model.roots[1].children[0]) == [.openInPane, .rename, .end]
            && TerminalsModel.standard(windows[1].children[0]) == [.openInPane, .end])
    r.check("headings and notes have no actions",
            all.filter { $0.kind == .group || $0.kind == .note }.allSatisfy { TerminalsModel.standard($0).isEmpty })
    r.check("tmux commands", TerminalTmux.arguments(.end, .window, id: "@2") == ["kill-window", "-t", "@2"]
            && TerminalTmux.arguments(.rename, .session, id: "$1", name: "a\u{1b}b") == ["rename-session", "-t", "$1", "--", "ab"])
    let ssh = TerminalTmux.ssh(SSHDestination(destination: "devbox", options: ["-p", "22"]), ["kill-session", "-t", "$1"], tty: false)
    r.check("ssh asks without prompting and quotes the remote command",
            ssh.contains("BatchMode=yes") && ssh.suffix(3) == ["--", "devbox", "'tmux' '-u' 'kill-session' '-t' '$1'"], "\(ssh)")
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["20"]
    guard (try? child.run()) != nil else { return r.check("a child process starts", false) }
    defer { child.terminate() }
    let pid = child.processIdentifier
    r.check("the pane's shell is the app's child above a process", ProcessTree.root(of: pid, under: getpid()) == pid)
    let row = ProcessTree.process(pid)
    let tree = TerminalTree.roots(panes: [.init(id: "p", title: "t", state: "Idle", processes: row.map { [$0] } ?? [])],
                                  tmux: [], remote: [])
    r.check("a running process is a row that can end",
            tree.first?.children.first?.children.first.map { TerminalsModel.standard($0) } == [.end])

    // A secret lying across the 200 character cut of a title is masked before the cut.
    let long = Process()
    long.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    long.arguments = ["-e", "sleep 20", String(repeating: "a", count: 140),
                      "https://bob:S3cretPassw0rdS3cretPassw0rdS3cret@example.com/x"]
    guard (try? long.run()) != nil else { return r.check("perl starts", false) }
    defer { long.terminate() }
    usleep(200_000)
    let secretTree = TerminalTree.roots(panes: [.init(id: "p", title: "t", state: "Idle",
                                                      processes: ProcessTree.process(long.processIdentifier).map { [$0] } ?? [])],
                                        tmux: [], remote: [])
    let secretTitle = secretTree.first?.children.first?.children.first?.title ?? ""
    r.check("a long command's secret is masked before the cut", secretTitle.contains("perl") && !secretTitle.contains("S3cret"), secretTitle)
}

/// The ssh tmux listing through a stand-in ssh that runs the remote command in a local shell, with a
/// stand-in tmux: the quoting and the format survive the round trip.
@MainActor
private func checkRemote(_ r: Report) async {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-inspector-ssh-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir); unsetenv("BRATTY_SSH_BIN") }
    let ssh = dir.appendingPathComponent("ssh"), tmux = dir.appendingPathComponent("tmux")
    // The last argument is the -F format: print one record with each #{field} filled in.
    let fake = #"""
    #!/bin/sh
    for last; do :; done
    printf '%s\n' "$last" | sed -e 's/#{pid}/900/' -e 's/#{session_id}/$1/' -e 's/#{window_id}/@1/' -e 's/#{pane_id}/%1/' \
      -e 's/#{session_name}/build/' -e 's/#{window_name}/watch/' -e 's/#{[a-z_]*}/0/g'
    """#
    do {
        try Data(fake.utf8).write(to: tmux)
        try Data("#!/bin/sh\nfor last; do :; done\nPATH='\(dir.path)':$PATH exec /bin/sh -c \"$last\"\n".utf8).write(to: ssh)
        for url in [ssh, tmux] { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
    } catch { return r.check("stand-in ssh", false, "\(error)") }
    setenv("BRATTY_SSH_BIN", ssh.path, 1)
    let server = await InspectorPage.ask(SSHDestination(destination: "devbox"))
    r.check("tmux sessions are listed over ssh", server.problem.isEmpty && server.panes.map(\.sessionName) == ["build"],
            "\(server.panes.map(\.sessionName)) \(server.problem)")
}

/// The pages against a real (never shown) window: a pane's scrollback and what runs under it.
@MainActor
private func checkLivePane(_ r: Report) async {
    let c = makeController()
    defer { c.shutdown() }
    guard let pane = c.model.selected?.panes.first else { return r.check("a pane to inspect", false) }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-inspector-live-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    guard let file = try? fixture(.claude, dir) else { return r.check("claude fixture", false) }
    c.root.layoutSubtreeIfNeeded()
    await sleepMs(600)
    let filler = (0..<300).map { "output line \($0)" }.joined(separator: "\r\n")
    r.check("text reaches the pane", pane.surface.printOutput("\r\n> Fix the sync\r\n\r\n" + filler + "\r\n"))
    await sleepMs(600)
    let lines = pane.surface.screenLines()
    r.check("the screen is read with its scrollback", lines.count > 300 && lines.contains("> Fix the sync"),
            "\(lines.count) rows")

    let context = SidePanelContext(workspaceID: c.model.selected!.id, paneID: pane.id, directory: nil,
                                   agentKind: .claude, transcriptPath: file.path)
    let steps = InspectorPage(controller: c, kind: .steps)
    steps.follow(context)
    steps.setShown(true)
    for _ in 0..<40 where steps.inspector.steps.isEmpty { await sleepMs(100) }
    r.check("the page reads the followed session", steps.inspector.state == .ready && steps.inspector.steps.first?.turn == 0)
    func visible() -> Bool { pane.surface.viewportRows().rows.contains { $0.text == "> Fix the sync" } }
    let before = visible()
    steps.inspector.jump?(0)
    for _ in 0..<30 where !visible() { await sleepMs(100) }
    r.check("jump to a turn scrolls the terminal to its prompt", !before && visible())
    steps.setShown(false)

    let terminals = InspectorPage(controller: c, kind: .terminals)
    terminals.follow(context)
    terminals.setShown(true)
    func children() -> [TerminalNode] { terminals.terminals.roots.first?.children.first?.children ?? [] }
    for _ in 0..<80 where children().isEmpty { await sleepMs(100) }
    r.check("what runs under a pane is listed and can be ended",
            children().contains { if case .process = $0.target { true } else { false } },
            "\(terminals.terminals.roots.first?.children.map(\.title) ?? []) \(children().map(\.title))")
    terminals.setShown(false)
}

/// Lays the view out in a window off every display and returns how long that took.
@MainActor
private func render(_ view: some View, width: CGFloat, height: CGFloat, dark: Bool, to file: URL?) async -> TimeInterval {
    let start = Date()
    let v = NSHostingView(rootView: view.frame(width: width, height: height)
        .background(Color(nsColor: .clear)))
    v.frame = NSRect(x: 0, y: 0, width: width, height: height)
    let w = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: height),
                     styleMask: [.borderless], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    w.contentView = v
    v.layoutSubtreeIfNeeded()
    let took = Date().timeIntervalSince(start)
    if let file {
        await sleepMs(350)
        v.layoutSubtreeIfNeeded()
        if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.effectiveAppearance.performAsCurrentDrawingAppearance { v.cacheDisplay(in: v.bounds, to: rep) }
            try? rep.representation(using: .png, properties: [:])?.write(to: file)
        }
    }
    w.contentView = nil
    w.close()
    return took
}

@MainActor
func runInspector() async -> Int32 {
    let r = Report()
    r.section = "inspector"
    let big = sampleModel(steps: 5_000)
    r.check("filter keeps only the kinds asked for",
            SessionStepsView.visible(big.steps, hidden: [.thought, .script, .file]).count == 1_250)
    let tree = sampleTerminals().roots
    r.check("tree flattens with depth", TerminalsView.flatten(tree, closed: []).map(\.1).prefix(5) == [0, 1, 2, 2, 2])
    r.check("a closed branch hides its rows", TerminalsView.flatten(tree, closed: ["group/panes"]).map(\.0.id).prefix(2) == ["group/panes", "group/tmux"])
    checkTerminals(r)
    await checkAdapters(r)
    await checkLivePane(r)
    await checkRemote(r)
    var took = await render(SessionStepsView(model: big), width: 340, height: 700, dark: true, to: nil)
    r.check("5,000 steps lay out in under 1 s", took < 1, "\(took)")
    for tab in [SessionInfoTab.data, .context] {
        took = await render(SessionInfoView(model: big, tab: tab), width: 340, height: 700, dark: true, to: nil)
        r.check("\(tab.rawValue) with 5,000 entries lays out in under 1 s", took < 1, "\(took)")
    }
    let empty = InspectorModel()
    for state in [InspectorState.loading, .noSession, .ready, .failed("The session file cannot be read.")] {
        empty.state = state
        for tab in SessionInfoTab.allCases {
            _ = await render(SessionInfoView(model: empty, tab: tab), width: 340, height: 500, dark: true, to: nil)
        }
    }
    r.check("every state and tab of an empty session lays out", true)
    print("inspector: \(r.passed) passed, \(r.failed) failed")
    return r.failed == 0 ? 0 : 1
}

@MainActor
func runInspectorShots(_ dir: URL) async -> Int32 {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let model = sampleModel()
    let terminals = sampleTerminals()
    for width in [340.0, 560.0] {
        for dark in [true, false] {
            let suffix = "-\(Int(width))-\(dark ? "dark" : "light").png"
            func shot(_ view: some View, _ name: String, height: CGFloat = 1000) async {
                let page = view.background(Color(nsColor: BrattyTokens.Colors.windowBackground.nsColor))
                _ = await render(page, width: width, height: height, dark: dark, to: dir.appendingPathComponent(name + suffix))
            }
            await shot(SessionStepsView(model: model), "steps")
            await shot(TerminalsView(model: terminals), "terminals", height: 700)
            for tab in SessionInfoTab.allCases { await shot(SessionInfoView(model: model, tab: tab), tab.rawValue) }
        }
    }
    return 0
}
