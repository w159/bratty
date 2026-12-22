import Foundation
import Testing
@testable import BrattyAgents

private struct Home {
    let url: URL
    var path: String { url.path }
    var env: [String: String] { ["HOME": path, "PATH": path + "/bin"] }
    var roots: AgentRoots { AgentRoots(environment: env) }

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-overview-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func write(_ rel: String, _ text: String) throws {
        let f = url.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: f, atomically: false, encoding: .utf8)
    }

    func read(_ rel: String) -> String { (try? String(contentsOfFile: path + "/" + rel, encoding: .utf8)) ?? "" }
    func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: path + "/" + rel) }
    func remove() { try? FileManager.default.removeItem(at: url) }

    func fake(_ name: String) throws {
        try write("bin/" + name, "#!/bin/sh\nexit 0\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path + "/bin/" + name)
    }

    func apply(_ plan: SyncPlan) async -> SyncOutcome {
        let bin = path + "/trash-"
        return await SyncApplier(environment: env) {
            let to = bin + UUID().uuidString
            try FileManager.default.moveItem(atPath: $0.path, toPath: to)
            return URL(fileURLWithPath: to)
        }.apply(plan)
    }
}

private let secret = ["SUPER", "SECRET", "VALUE"].joined()

private func commands(_ plan: SyncPlan) -> [[String]] {
    plan.steps.compactMap { if case let .command(a) = $0.kind { a } else { nil } }
}

private func row(_ h: Home, _ kind: ItemKind, _ name: String) -> OverviewRow? {
    AgentOverview.read(roots: h.roots).rows.first { $0.kind == kind && $0.name == name }
}

private func states(_ r: OverviewRow?) -> [CellState] { AgentID.allCases.compactMap { r?.cells[$0] } }

@Test func comparesServersWithoutValues() throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".claude.json", #"{"mcpServers": {"s": {"command": "srv", "env": {"API_KEY": "\#(secret)"}}, "d": {"command": "a"}}}"#)
    try h.write(".codex/config.toml", "[mcp_servers.s]\ncommand = \"srv\"\n[mcp_servers.d]\ncommand = \"b\"\n")
    try h.write(".omp/agent/mcp.json", #"{"mcpServers": {"s": {"command": "srv"}}}"#)
    #expect(states(row(h, .mcp, "s")) == [.present, .present, .present, .missing])
    let d = row(h, .mcp, "d")
    #expect(states(d) == [.present, .differs, .missing, .missing])
    #expect(d?.replacements == [.init(from: .codex, to: .claude), .init(from: .claude, to: .codex)])
    #expect(d?.hasDifference == true)
    #expect(!String(describing: AgentOverview.read(roots: h.roots)).contains(secret))
}

@Test func comparesSkillsAgentsHooksPlugins() throws {
    let h = try Home()
    defer { h.remove() }
    try h.write("repo/osprey.json", "{}")
    try h.write(".claude/skills/k/SKILL.md", "one")
    try h.write(".agents/skills/k/SKILL.md", "two")
    try h.write("repo/pi-skills/m/SKILL.md", "x")
    try h.write(".claude/agents/r.md", "---\nname: r\ndescription: \"d\"\n---\n\nReview.\n")
    try h.write(".codex/agents/r.toml", "name = \"r\"\ndescription = \"d\"\ndeveloper_instructions = '''\nReview.'''\n")
    try h.write(".claude/settings.json", #"{"enabledPlugins": {"p@m": true}, "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say TOKEN=\#(secret)"}]}]}}"#)
    try FileManager.default.createDirectory(atPath: h.path + "/.pi/agent", withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: h.path + "/.pi/agent/skills", withDestinationPath: h.path + "/repo/pi-skills")
    // omp reads claude's and codex's skills.
    #expect(states(row(h, .skill, "k")) == [.present, .differs, .present, .differs])
    #expect(row(h, .skill, "k")?.choices[.omp] == nil)
    #expect(states(row(h, .agent, "r")) == [.present, .present, .missing, .missing])
    let overview = AgentOverview.read(roots: h.roots)
    let hook = overview.rows.first { $0.kind == .hook }
    #expect(states(hook) == [.present, .missing, .notPossible, .notPossible])
    #expect(!String(describing: overview).contains(secret))
    #expect(states(row(h, .plugin, "p@m")) == [.present, .missing, .missing, .missing])
    #expect(row(h, .plugin, "p@m")?.copies == [])
}

@Test func transferCopiesAgentsAndHooks() async throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".claude/agents/r.md", "---\nname: r\ndescription: \"d\"\n---\n\nReview.\n")
    try h.write(".claude/settings.json", #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}"#)
    for r in AgentOverview.read(roots: h.roots).rows {
        let plan = AgentOverview.transfer(r, .init(from: .claude, to: .codex), roots: h.roots)
        #expect(await h.apply(plan).failure == nil)
    }
    #expect(h.read(".codex/agents/r.toml").contains("Review."))
    #expect(h.read(".codex/hooks.json").contains("say done"))
}

@Test func replaceIsOffByDefault() async throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".claude.json", #"{"mcpServers": {"s": {"command": "new"}, "t": {"command": "added"}}}"#)
    try h.write(".omp/agent/mcp.json", #"{"mcpServers": {"s": {"command": "old", "env": {"K": "\#(secret)"}}}}"#)
    try h.write(".claude/skills/k/SKILL.md", "new")
    try h.write(".pi/agent/skills/k/SKILL.md", "old")
    try h.write(".claude/agents/r.md", "---\nname: r\ndescription: \"d\"\n---\n\nNew.\n")
    try h.write(".pi/agent/agents/r.md", "---\nname: r\ndescription: \"d\"\n---\n\nOld.\n")
    let choices: [SyncChoice] = [.mcp("s"), .mcp("t"), .skill("k"), .agent("r")]
    let keep = SyncPlanner.plan(source: .claude, targets: [.pi, .omp], choices: [.skill("k"), .agent("r"), .mcp("s")], roots: h.roots)
    #expect(!keep.steps.contains { if case .trash = $0.kind { true } else { $0.target == .omp && $0.summary.contains("change in") } })
    let plan = SyncPlanner.plan(source: .claude, targets: [.omp, .pi], choices: choices, replace: true, roots: h.roots)
    #expect(!plan.steps.map(\.summary).joined().contains(secret))
    #expect(await h.apply(plan).failure == nil)
    let omp = try SyncPlanner.read(.omp, h.roots)
    // The server with env keeps it, with a warning.
    #expect(omp["s"]?.command == ["new"] && omp["s"]?.envNames == ["K"] && omp["t"]?.command == ["added"])
    #expect(plan.gaps.contains { $0.hasPrefix("omp: s keeps env") })
    #expect(h.read(".pi/agent/skills/k/SKILL.md") == "new")
    #expect(h.read(".pi/agent/agents/r.md").contains("New."))
}

@Test func replaceKeepsEnv() async throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".claude.json", #"{"mcpServers": {"s": {"command": "new"}}}"#)
    try h.write(".codex/config.toml", "[mcp_servers.s]\ncommand = \"old\"\n[mcp_servers.s.env]\nK = \"v\"\n")
    let plan = SyncPlanner.plan(source: .claude, targets: [.codex], choices: [.mcp("s")], replace: true, roots: h.roots)
    #expect(plan.gaps.contains { $0.contains("keeps env") })
    #expect(await h.apply(plan).failure == nil)
    #expect(try SyncPlanner.read(.codex, h.roots)["s"]?.command == ["new"])
    #expect(try SyncPlanner.read(.codex, h.roots)["s"]?.envNames == ["K"])
}

@Test func settingsForEveryTargetAndSameFileOnce() throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".codex/hooks.json", #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}"#)
    let plan = SyncPlanner.plan(source: .codex, targets: [.claude, .pi], choices: [.setting(key: "theme", value: "dark"), .hook("Stop|0|0")], roots: h.roots)
    let edits = plan.steps.compactMap { if case let .edit(path, _, _, _) = $0.kind { path } else { nil } }
    #expect(edits == [h.path + "/.claude/settings.json", h.path + "/.pi/agent/settings.json"])
    #expect(!plan.gaps.contains { $0.contains("preview this again") })
    #expect(plan.gaps.contains { $0.hasPrefix("pi: pi has no command hooks") })
}

@Test func piPackagesUsePisCommands() throws {
    let h = try Home()
    defer { h.remove() }
    try h.fake("pi")
    func plan(_ a: PluginAction, _ name: String) -> SyncPlan {
        ManagePlanner.plugin(a, name, agent: .pi, roots: h.roots, environment: h.env)
    }
    #expect(commands(plan(.install, "npm:@example/pi-tools@1.0.0")) == [["pi", "install", "npm:@example/pi-tools@1.0.0"]])
    #expect(commands(plan(.install, "/opt/pkg")) == [["pi", "install", "/opt/pkg"]])
    #expect(commands(plan(.uninstall, "git:github.com/a/b@v1")) == [["pi", "remove", "git:github.com/a/b@v1"]])
    #expect(commands(plan(.update, "npm:x")) == [["pi", "update", "--extensions"]])
    #expect(plan(.install, "npm:x").gaps.contains { $0.contains("runs code") })
    #expect(commands(plan(.install, "./local")).isEmpty)
    #expect(commands(plan(.install, "-l")).isEmpty)
}

@Test func marketplaceCommands() throws {
    let h = try Home()
    defer { h.remove() }
    func argv(_ a: MarketplaceAction, _ agent: AgentID, _ value: String = "") -> [[String]] {
        commands(ManagePlanner.marketplace(a, value, agent: agent, roots: h.roots))
    }
    #expect(argv(.add, .claude, "owner/repo") == [["claude", "plugin", "marketplace", "add", "owner/repo"]])
    #expect(argv(.remove, .claude, "m") == [["claude", "plugin", "marketplace", "remove", "m"]])
    #expect(argv(.refresh, .claude) == [["claude", "plugin", "marketplace", "update"]])
    #expect(argv(.add, .codex, "owner/repo") == [["codex", "plugin", "marketplace", "add", "owner/repo"]])
    #expect(argv(.remove, .codex, "m") == [["codex", "plugin", "marketplace", "remove", "m"]])
    #expect(argv(.refresh, .codex) == [["codex", "plugin", "marketplace", "upgrade"]])
    #expect(ManagePlanner.marketplaceList(.codex) == ["codex", "plugin", "marketplace", "list"])
    #expect(ManagePlanner.marketplaceList(.pi) == nil)
    #expect(argv(.add, .pi, "owner/repo").isEmpty)
    #expect(argv(.add, .claude, "-y").isEmpty)
    #expect(argv(.add, .claude, "https://u:\(secret)@example.invalid/m").isEmpty)
    let update = ManagePlanner.plugin(.update, "p@m", agent: .codex, roots: h.roots, environment: h.env)
    #expect(commands(update) == [["codex", "plugin", "marketplace", "upgrade"]])
    #expect(update.gaps.contains { $0.contains("no plugin update") })
}
