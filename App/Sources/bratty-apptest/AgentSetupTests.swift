import AppKit
import BrattyAgents
import SwiftUI
@testable import BrattyUI

// `bratty-apptest --agent-setup` and `--agent-setup-shots D`: Agent Setup over made-up temp homes.
// No real agent file, library or Trash is touched and no agent CLI runs.

@MainActor
private struct SetupHome {
    let path: String
    let environment: [String: String]
    let model: AgentSetupModel

    init() {
        let fm = FileManager.default
        // Resolved, so link targets compare equal (/var is a link).
        try? fm.createDirectory(atPath: NSTemporaryDirectory(), withIntermediateDirectories: true)
        let base = realpath(NSTemporaryDirectory(), nil).map { String(cString: $0) } ?? NSTemporaryDirectory()
        path = base + "/bratty-setup-" + UUID().uuidString
        let trash = path + "/trash"
        environment = ["HOME": path, "PATH": path + "/bin"]
        try? fm.createDirectory(atPath: trash, withIntermediateDirectories: true)
        let applier = SyncApplier(environment: environment) { url in
            let to = URL(fileURLWithPath: trash + "/" + UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: to)
            return to
        }
        model = AgentSetupModel(environment: environment, applier: applier)
    }

    func write(_ rel: String, _ text: String) {
        let full = path + "/" + rel
        try? FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        try? text.write(toFile: full, atomically: true, encoding: .utf8)
    }
    func read(_ rel: String) -> String { (try? String(contentsOfFile: path + "/" + rel, encoding: .utf8)) ?? "" }
    func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: path + "/" + rel) }
    func link(_ rel: String, to: String) {
        let full = path + "/" + rel
        try? FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        try? FileManager.default.createSymbolicLink(atPath: full, withDestinationPath: path + "/" + to)
    }
    func delete() { try? FileManager.default.removeItem(atPath: path) }

    func row(_ name: String) -> SetupRow? { model.rows.first { $0.name == name } }
    func open(_ tab: SetupTab) async { model.tab = tab; await model.load() }
    /// The one confirm of the sheet.
    @discardableResult
    func confirm(alternate: Bool = false) async -> Bool {
        guard let pending = model.pending else { return false }
        return await model.apply(pending, alternate: alternate)
    }
}

private func markdown(_ name: String, _ description: String) -> String {
    "---\nname: \(name)\ndescription: \(description)\n---\n\(description)\n"
}

private func stopHook(_ command: String) -> String {
    #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "\#(command)"}]}]}, "model": "opus"}"#
}

@MainActor
func runAgentSetup() async -> Int32 {
    let r = Report()
    r.section = "agent-setup"
    let h = SetupHome()
    defer { h.delete() }
    let m = h.model
    h.write("repo/osprey.json", "{}")
    h.write("repo/skills/shared/SKILL.md", markdown("shared", "A linked skill."))
    h.link(".claude/skills/shared", to: "repo/skills/shared")
    h.write(".claude/skills/release-notes/SKILL.md", markdown("release-notes", "Write the release notes."))
    h.write(".claude/skills/code-review/SKILL.md", markdown("code-review", "Review the diff."))
    h.write(".claude/agents/test-writer.md", markdown("test-writer", "Writes the failing test first."))
    h.write(".claude/agents/reviewer.md", markdown("reviewer", "Reviews."))
    h.write(".claude.json", #"{"mcpServers": {"docs-search": {"command": "docs-search"}}}"#)
    h.write(".claude/settings.json", stopHook("say done"))
    h.write(".codex/hooks.json", stopHook("say codex"))

    await h.open(.skill)
    r.check("one list", m.rows.map(\.name) == ["code-review", "release-notes", "shared"], "\(m.rows.map(\.name))")

    // A linked skill goes; its original stays.
    if let row = h.row("shared") { m.askRemove([row]) }
    r.check("sheet says only the link", m.pending?.effects.first?.what.hasPrefix("Link removed. The original stays") == true,
            "\(m.pending?.effects.map(\.what) ?? [])")
    r.check("nothing before confirm", h.exists(".claude/skills/shared/SKILL.md"))
    await h.confirm()
    r.check("link removed, original stays", !h.exists(".claude/skills/shared") && h.exists("repo/skills/shared/SKILL.md"),
            m.failure ?? "")

    // Off and on again gives the same bytes; undo does the same.
    for (tab, name, file) in [(SetupTab.mcp, "docs-search", ".claude.json"), (.hook, "Stop", ".claude/settings.json"),
                              (.skill, "code-review", ".claude/skills/code-review/SKILL.md")] {
        await h.open(tab)
        m.agentFilter = .claude
        let before = h.read(file)
        let row = m.shown.first { $0.name == name }
        if let row { await m.setOn([row], false) }
        let off = h.read(file)
        r.check("\(tab.rawValue) off", off != before && m.shown.first { $0.name == name }?.isOn == false, m.failure ?? "")
        await m.runUndo()
        r.check("\(tab.rawValue) undo gives the same bytes", h.read(file) == before, m.failure ?? h.read(file))
        m.agentFilter = nil
    }

    // Filters and select all act only on what is shown.
    await h.open(.skill)
    m.search = "release"
    m.selectAll()
    m.search = ""
    r.check("select all takes only shown", m.selected.map(\.name) == ["release-notes"], "\(m.selected.map(\.name))")
    m.selectAll()
    m.search = "code"
    r.check("bulk acts only on shown", m.selected.map(\.name) == ["code-review"])
    m.search = ""
    m.selection = []
    m.click(m.shown[0].id)
    m.click(m.shown[1].id, range: true)
    r.check("shift range", m.selected.count == 2)

    // Copy to a second agent.
    if let row = h.row("code-review") { m.copy([row], to: .codex) }
    await h.confirm()
    r.check("copy skill", h.exists(".codex/skills/code-review/SKILL.md")
            || h.row("code-review")?.items(.codex).isEmpty == false, m.failure ?? "")
    await h.open(.agent)
    if let row = h.row("reviewer") { await m.tapMark(row, "omp") }
    await h.confirm()
    r.check("tap a missing mark copies", h.row("reviewer")?.items(.omp).isEmpty == false, m.failure ?? "")

    // Bulk remove, one confirm each.
    for tab in [SetupTab.skill, .agent, .hook] {
        await h.open(tab)
        m.selectAll()
        m.askRemove(m.selected)
        r.check("\(tab.rawValue) one sheet", m.pending?.confirm.hasPrefix("Remove") == true)
        await h.confirm()
        r.check("\(tab.rawValue) all removed", m.rows.isEmpty, "\(m.rows.map(\.name)) \(m.failure ?? "")")
    }
    r.check("original untouched", h.exists("repo/skills/shared/SKILL.md"))

    // A broken settings file is refused and stays as it is.
    let settings = h.read(".claude/settings.json")
    let saved = await m.save(h.path + "/.claude/settings.json", old: settings, new: "{ broken", agent: .claude)
    r.check("broken JSON refused", !saved && h.read(".claude/settings.json") == settings
            && m.failure?.contains("not saved") == true, m.failure ?? "")
    h.write(".claude/settings.json", #"{"model": "other"}"#)
    let stale = await m.save(h.path + "/.claude/settings.json", old: settings, new: "{}", agent: .claude)
    r.check("changed on disk refused", !stale && h.read(".claude/settings.json") == #"{"model": "other"}"#)
    await m.setSetting("model", "sonnet", agent: .claude)
    await h.open(.settings)
    r.check("setting saved", m.settings.contains { $0.key == "model" && $0.value == "sonnet" },
            "\(m.settings.map(\.key)) \(m.failure ?? "")")

    await libraryChecks(r)
    await moveChecks(r)
    await lookChecks(r)
    await editChecks(r)
    await renderChecks(r, m)

    print("agent-setup: \(r.passed) passed, \(r.failed) failed")
    return r.failed == 0 ? 0 : 1
}

@MainActor
private func makeLibrary(_ h: SetupHome, agents: [String], extra: [String] = []) {
    h.write("library/osprey.json", "{\"targets\": {\"claude\": {\"enabled\": true}, \"codex\": {\"enabled\": true}}}\n")
    let entries = (agents + extra).map { #"{"id": "\#($0)", "source": "agents/\#($0).md"}"# }.joined(separator: ",\n")
    h.write("library/registry/active.json", "{\"agents\": [\n\(entries)\n], \"skills\": []}\n")
    for name in agents { h.write("library/assets/agents/\(name).md", markdown(name, "Does \(name) work.")) }
    try? AgentLibrary.choose(h.path + "/library", roots: AgentRoots(environment: h.environment))
}

@MainActor
private func moveChecks(_ r: Report) async {
    let h = SetupHome()
    defer { h.delete() }
    let m = h.model
    h.write("checkout/osprey.json", "{\"targets\": {\"claude\": {\"enabled\": true}}}\n")
    h.write("checkout/registry/active.json", "{\"agents\": [{\"id\": \"planner\", \"source\": \"agents/planner.md\"}], \"skills\": []}\n")
    h.write("checkout/assets/agents/planner.md", markdown("planner", "Plans."))
    h.link(".claude/agents/planner.md", to: "checkout/assets/agents/planner.md")
    await h.open(.library)
    r.check("move card", m.snapshot.library == nil && m.snapshot.move?.links == 1, m.snapshot.move?.text ?? "no card")
    m.askMove()
    r.check("move sheet counts per agent", m.pending?.effects.map(\.name) == ["claude"])
    await h.confirm()
    let own = AgentLibrary.defaultRoot(AgentRoots(environment: h.environment))
    r.check("moved library shown", m.snapshot.library?.root == own && m.snapshot.move == nil, m.failure ?? "")
}

@MainActor
private func libraryChecks(_ r: Report) async {
    let h = SetupHome()
    defer { h.delete() }
    let m = h.model
    makeLibrary(h, agents: ["planner", "reviewer"], extra: ["ghost"])
    await h.open(.library)
    r.check("library listed", m.rows.count == 3 && m.snapshot.library != nil, "\(m.rows.map(\.name))")
    r.check("missing source counted", m.snapshot.missingSources.map(\.name) == ["ghost"])
    m.askCleanUp()
    await h.confirm()
    r.check("clean up", m.rows.count == 2 && m.snapshot.missingSources.isEmpty, m.failure ?? "")
    r.check("differences per agent", m.snapshot.differences[.claude] != nil && m.snapshot.differences[.codex] != nil)
    m.askSync([.claude, .codex])
    await h.confirm()
    r.check("sync", h.exists(".claude/agents/planner.md") && h.exists(".codex/agents/planner.toml")
            && m.snapshot.differences[.claude] == nil, m.failure ?? "")

    await h.open(.agent)
    m.agentFilter = .claude
    if let row = h.row("planner") { m.askRemove([row]) }
    r.check("remove from claude is the default", m.pending?.confirm == "Remove from claude"
            && m.pending?.alternate?.label == "Remove from all agents"
            && m.pending?.notes.contains("The original stays in the library.") == true, m.pending?.confirm ?? "")
    await h.confirm()
    m.agentFilter = nil
    r.check("off for claude, on for codex", !h.exists(".claude/agents/planner.md") && h.exists(".codex/agents/planner.toml")
            && h.exists("library/assets/agents/planner.md"), m.failure ?? "")
    await h.open(.library)
    m.askSync([.claude, .codex])
    r.check("does not return after sync", m.pending?.canApply == false, "\(m.pending?.lines ?? [])")
    m.pending = nil
}

/// The mixed switch, the library filters, the readable remove list, and filtering speed with 600 items.
@MainActor
private func lookChecks(_ r: Report) async {
    let h = SetupHome()
    defer { h.delete() }
    let m = h.model
    let names = (1...600).map { "helper-\($0)" }
    makeLibrary(h, agents: names, extra: ["ghost"])
    h.write(".claude/skills/one/SKILL.md", markdown("one", "One."))
    h.write(".claude/skills/two/SKILL.md", markdown("two", "Two."))
    await h.open(.library)
    m.stateFilter = .missing
    r.check("missing source filter", m.shown.map(\.name) == ["ghost"], "\(m.shown.map(\.name).prefix(3))")
    m.stateFilter = .all
    if let row = h.row("helper-1") {
        await m.setOn([row], true, target: .claude)
        await m.setOn([row], true, target: .codex)
        r.check("on everywhere is not mixed", h.row("helper-1")?.isOn == true && h.row("helper-1")?.isMixed == false,
                "\(h.row("helper-1")?.marks ?? [:]) \(m.failure ?? "")")
        if let row = h.row("helper-1") { await m.setOn([row], false, target: .claude) }
        r.check("off for one agent is mixed", h.row("helper-1")?.isMixed == true, "\(h.row("helper-1")?.marks ?? [:])")
    }
    r.check("agent counts", m.onCount("codex") >= 1, "\(m.onCount("codex"))")
    let clock = ContinuousClock()
    var worst = Duration.zero
    for q in ["h", "he", "hel", "help", "helper-5", "helper-59", "", "zzz", ""] {
        worst = max(worst, clock.measure { m.search = q })
    }
    for filter in SetupStateFilter.choices(.library) { worst = max(worst, clock.measure { m.stateFilter = filter }) }
    m.stateFilter = .all
    let ms = Double(worst.components.attoseconds) / 1e15 + Double(worst.components.seconds) * 1000
    print("      filter of \(m.rows.count) items, slowest key press: \(String(format: "%.1f", ms)) ms")
    r.check("filtering 600 items takes under 50 ms", m.rows.count == 601 && ms < 50, "\(ms) ms")

    await h.open(.skill)
    m.selectAll()
    m.askRemove(m.selected)
    r.check("remove sheet lists each item", m.pending?.effects.map(\.name).sorted() == ["one", "two"]
            && m.pending?.effects.allSatisfy { $0.agent == "claude" && $0.what == "Moved to the Trash" } == true
            && m.pending?.destructive == true, "\(m.pending?.effects.map(\.what) ?? [])")
    m.pending = nil
}

/// Adding, the pane's hook and MCP editing, "Add to Library", "Create library" and plugin update.
@MainActor
private func editChecks(_ r: Report) async {
    let h = SetupHome()
    defer { h.delete() }
    let m = h.model
    let roots = m.roots
    h.write("source/added/SKILL.md", markdown("added", "An added skill."))
    m.ask("Add skill", "Add Skill", [.claude]) { ManagePlanner.addSkill(from: h.path + "/source/added", agent: $0, roots: roots) }
    await h.confirm()
    r.check("add skill", h.exists(".claude/skills/added/SKILL.md"), m.failure ?? "")
    m.ask("New agent", "Add Agent", [.claude]) {
        ManagePlanner.newAgent("fresh", description: "Fresh.", prompt: "Do it.", agent: $0, roots: roots)
    }
    await h.confirm()
    r.check("add agent", h.read(".claude/agents/fresh.md").contains("Do it."), m.failure ?? "")
    m.ask("New hook", "Add Hook", [.claude]) {
        ManagePlanner.addHook(event: "Stop", matcher: "", command: "say one", agent: $0, roots: roots)
    }
    await h.confirm()
    r.check("add hook", h.read(".claude/settings.json").contains("say one"), m.failure ?? "")
    await h.open(.hook)
    if let hook = m.rows.first?.items.first?.hook {
        await m.saveHook(hook, event: "Stop", matcher: "", command: "say two")
    }
    let settings = h.read(".claude/settings.json")
    r.check("edit hook replaces the old one", settings.contains("say two") && !settings.contains("say one"), m.failure ?? settings)
    m.ask("New MCP server", "Add Server", [.claude]) { ManagePlanner.addMCP("search", target: "search-server", agent: $0, roots: roots) }
    await h.confirm()
    r.check("add MCP server", h.read(".claude.json").contains("search-server"), m.failure ?? "")
    await m.saveMCP("search", target: "other-server --stdio", agent: .claude)
    r.check("edit MCP server", ManagePlanner.mcpTarget("search", agent: .claude, roots: roots) == "other-server --stdio",
            m.failure ?? h.read(".claude.json"))
    m.ask("Update tool", "Update", [.claude]) {
        ManagePlanner.plugin(.update, "tool@market", agent: $0, roots: roots, environment: h.environment)
    }
    r.check("plugin update asks first", m.pending?.lines.isEmpty == false || m.pending?.gaps.isEmpty == false,
            "\(m.pending?.lines ?? [])")
    m.pending = nil

    m.createLibrary(at: h.path + "/new-library")
    await h.confirm()
    await h.open(.library)
    r.check("create library", h.exists("new-library/registry/active.json") && m.snapshot.library != nil, m.failure ?? "")
    await h.open(.skill)
    if let row = h.row("added") { m.addToLibrary(row) }
    await h.confirm()
    await h.open(.library)
    r.check("add to library", h.row("added") != nil && h.exists(".claude/skills/added/SKILL.md"),
            "\(m.rows.map(\.name)) \(m.failure ?? "")")
}

/// Every tab and the inspector draw without a window.
@MainActor
private func renderChecks(_ r: Report, _ m: AgentSetupModel) async {
    for tab in SetupTab.allCases {
        m.tab = tab
        await m.load()
        m.focus = m.rows.first?.id
        let image = await setupImage(AgentSetupView(model: m), NSSize(width: 800, height: 640), dark: false)
        r.check("\(tab.rawValue) renders", (image?.pixelsWide ?? 0) >= 800)
    }
}

@MainActor
private func setupImage(_ root: some View, _ size: NSSize?, dark: Bool) async -> NSBitmapImageRep? {
    // No size: a sheet, drawn at the size it asks for.
    let size = size ?? NSHostingView(rootView: root).fittingSize
    let view = NSHostingView(rootView: root.frame(width: size.width, height: size.height)
        .background(BrattyTokensBackground()))
    view.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    await sleepMs(350)
    view.layoutSubtreeIfNeeded()
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    if let rep { view.cacheDisplay(in: view.bounds, to: rep) }
    window.close()
    return rep
}

private struct BrattyTokensBackground: View {
    var body: some View { Color(nsColor: .windowBackgroundColor) }
}

@MainActor
func runAgentSetupShots(_ out: URL) async -> Int32 {
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let h = SetupHome()
    defer { h.delete() }
    let m = h.model
    DashPath.home = h.path
    let names = ["planner", "reviewer", "test-writer", "release-captain"] + (1...296).map { "helper-\($0)" }
    makeLibrary(h, agents: names, extra: (1...190).map { "old-\($0)" })
    let roots = AgentRoots(environment: h.environment)
    if let library = AgentLibrary.locate(roots: roots) {
        _ = await SyncApplier(environment: h.environment).apply(library.sync(roots: roots), allowOutside: true)
    }
    for name in ["planner", "helper-3", "helper-4"] { try? FileManager.default.removeItem(atPath: h.path + "/.claude/agents/\(name).md") }
    for (name, text) in [("code-review", "Review a diff for bugs and missed cases."),
                         ("release-notes", "Write the release notes from the commits."),
                         ("incident-report", "Turn a timeline into a short report."),
                         ("data-migration", "Plan and check a schema change."),
                         ("accessibility-pass", "Check labels, focus order and contrast.")] {
        h.write(".claude/skills/\(name)/SKILL.md", markdown(name, text))
    }
    h.write(".codex/skills/code-review/SKILL.md", markdown("code-review", "Review a diff, tests first."))
    h.write(".omp/agent/skills/release-notes/SKILL.md", markdown("release-notes", "Write the release notes from the commits."))
    h.write("team/skills/style-guide/SKILL.md", markdown("style-guide", "The team's writing rules."))
    h.link(".claude/skills/style-guide", to: "team/skills/style-guide")
    h.write(".claude.json", #"{"mcpServers": {"docs-search": {"command": "docs-search", "args": ["--stdio"]}, "issue-tracker": {"url": "https://tracker.example.com/mcp", "type": "http"}}}"#)
    h.write(".codex/config.toml", "model = \"big\"\napproval_policy = \"never\"\n[mcp_servers.docs-search]\ncommand = \"docs-search\"\n")
    h.write(".claude/settings.json", #"{"model": "opus", "apiKeyHelper": "print-key", "permissions": {"defaultMode": "acceptEdits"}, "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}], "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "check-command.sh"}]}]}}"#)

    var written = 0
    func shoot(_ name: String, _ view: some View, _ size: NSSize? = NSSize(width: 1100, height: 860)) async {
        for dark in [false, true] {
            guard let rep = await setupImage(view, size, dark: dark),
                  let png = rep.representation(using: .png, properties: [:]) else { continue }
            let file = "\(name)-\(dark ? "dark" : "light").png"
            try? png.write(to: out.appendingPathComponent(file))
            written += 1
        }
    }
    await h.open(.skill)
    m.selection = Set(m.rows.prefix(3).map(\.id))
    await shoot("skills-selected", AgentSetupView(model: m))
    m.selection = []
    m.focus = h.row("code-review")?.id
    await shoot("inspector-editor", AgentSetupView(model: m))
    await shoot("skills-800", AgentSetupView(model: m), NSSize(width: 800, height: 640))
    m.focus = nil
    await shoot("skills-800-list", AgentSetupView(model: m), NSSize(width: 800, height: 640))
    if let row = h.row("style-guide") {
        m.askRemove([row])
        if let pending = m.pending { await shoot("remove-sheet", SetupConfirmSheet(model: m, pending: pending), nil) }
    }
    m.focus = nil
    m.selectAll()
    m.askRemove(m.selected)
    if let pending = m.pending { await shoot("remove-several-sheet", SetupConfirmSheet(model: m, pending: pending), nil) }
    m.pending = nil
    m.selection = []
    m.search = "zzz"
    await shoot("nothing-matches", AgentSetupView(model: m), NSSize(width: 800, height: 640))
    m.search = ""
    await shoot("add-agent", SetupAddSheet(model: m, what: .agent), nil)
    await shoot("add-hook", SetupAddSheet(model: m, what: .hook), nil)
    await shoot("add-mcp", SetupAddSheet(model: m, what: .mcp), nil)
    await h.open(.hook)
    m.focus = m.rows.first?.id
    await shoot("hook-inspector", AgentSetupView(model: m))
    m.focus = nil
    await h.open(.mcp)
    m.focus = m.rows.first?.id
    await shoot("mcp-inspector", AgentSetupView(model: m))
    m.focus = nil
    await h.open(.hook)
    await shoot("hooks", AgentSetupView(model: m))
    await h.open(.mcp)
    await shoot("mcp", AgentSetupView(model: m))
    await h.open(.settings)
    await shoot("settings", AgentSetupView(model: m))
    await h.open(.library)
    m.selection = Set(m.rows.prefix(2).map(\.id))
    await shoot("library", AgentSetupView(model: m))
    if let library = m.snapshot.library { m.snapshot.move = SetupMove(from: library, roots: roots) }
    await shoot("library-move", AgentSetupView(model: m))
    m.snapshot.move = nil
    m.selection = []
    m.focus = h.row("planner")?.id
    await shoot("library-inspector", AgentSetupView(model: m))
    m.focus = nil
    await shoot("library-800", AgentSetupView(model: m), NSSize(width: 800, height: 640))
    await shoot("sync-sheet", SetupSyncSheet(model: m), nil)
    if let row = m.rows.first(where: { $0.name == "reviewer" }) {
        m.askRemove([row])
        if let pending = m.pending { await shoot("remove-library-sheet", SetupConfirmSheet(model: m, pending: pending), nil) }
    }
    m.pending = nil
    await h.open(.agent)
    if let row = h.row("planner") ?? h.row("reviewer") {
        m.askRemove([row])
        if let pending = m.pending { await shoot("remove-shared-sheet", SetupConfirmSheet(model: m, pending: pending), nil) }
    }
    m.pending = nil
    await h.open(.plugin)
    await shoot("empty", AgentSetupView(model: m))
    print("wrote \(written) pictures to \(out.path)")
    return written > 0 ? 0 : 1
}

// The old mode names, until main.swift lists `--agent-setup`.
@MainActor func runAgentManager() async -> Int32 { await runAgentSetup() }
@MainActor func runAgentSync() async -> Int32 { 0 }
