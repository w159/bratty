import Foundation
import Testing
@testable import BrattyAgents

private struct Home {
    let url: URL
    var path: String { url.path }
    var env: [String: String] { ["HOME": path, "PATH": path + "/bin"] }
    var roots: AgentRoots { AgentRoots(environment: env) }

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-manage-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func write(_ rel: String, _ text: String) throws {
        let f = url.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: f, atomically: false, encoding: .utf8)
    }

    func read(_ rel: String) -> String { (try? String(contentsOfFile: path + "/" + rel, encoding: .utf8)) ?? "" }
    func remove() { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func apply(_ plan: SyncPlan) async -> SyncOutcome {
        let bin = path + "/trash-" + UUID().uuidString
        return await SyncApplier(environment: env) {
            try FileManager.default.moveItem(atPath: $0.path, toPath: bin)
            return URL(fileURLWithPath: bin)
        }.apply(plan)
    }
}

private let secret = "SUPERSECRETVALUE"

private func commands(_ plan: SyncPlan) -> [[String]] {
    plan.steps.compactMap { if case let .command(a) = $0.kind { a } else { nil } }
}

@Test func pluginCommands() throws {
    let h = try Home()
    defer { h.remove() }
    func argv(_ a: PluginAction, _ agent: AgentID) -> [[String]] {
        commands(ManagePlanner.plugin(a, "p@m", agent: agent, roots: h.roots, environment: h.env))
    }
    #expect(argv(.install, .claude) == [["claude", "plugin", "install", "--scope", "user", "p@m"]])
    #expect(argv(.uninstall, .claude) == [["claude", "plugin", "uninstall", "--scope", "user", "p@m"]])
    #expect(argv(.update, .claude) == [["claude", "plugin", "update", "--scope", "user", "p@m"]])
    #expect(argv(.install, .codex) == [["codex", "plugin", "add", "p@m"]])
    #expect(argv(.uninstall, .codex) == [["codex", "plugin", "remove", "p@m"]])
    #expect(argv(.update, .codex) == [["codex", "plugin", "marketplace", "upgrade"]])
    #expect(argv(.install, .omp) == [["omp", "plugin", "install", "p@m"]])
    #expect(argv(.update, .omp) == [["omp", "plugin", "upgrade", "p@m"]])
    let pi = ManagePlanner.plugin(.install, "x", agent: .pi, roots: h.roots, environment: h.env)
    #expect(pi.steps.isEmpty)
    #expect(commands(ManagePlanner.plugin(.install, "-x", agent: .claude, roots: h.roots, environment: h.env)) == [])
}

@Test func mcpEditKeepsOtherFields() async throws {
    let h = try Home()
    defer { h.remove() }
    let file = "{\n  \"z\": 1,\n  \"mcpServers\": {\n    \"a\": {\"command\": \"old\", \"args\": [\"1\"], \"cwd\": \"\(secret)\"},\n    \"b\": {\"command\": \"keep\"}\n  }\n}\n"
    try h.write(".omp/agent/mcp.json", file)
    let edit = ManagePlanner.editMCP("a", target: "new --flag", agent: .omp, roots: h.roots)
    #expect(!edit.steps.map(\.summary).joined().contains(secret))
    #expect(await h.apply(edit).failure == nil)
    #expect(h.read(".omp/agent/mcp.json") == file.replacingOccurrences(of: "\"old\"", with: "\"new\"")
        .replacingOccurrences(of: "[\"1\"]", with: "[\n      \"--flag\"\n    ]"))
    #expect(await h.apply(ManagePlanner.removeMCP("a", agent: .omp, roots: h.roots)).failure == nil)
    #expect(h.read(".omp/agent/mcp.json") == "{\n  \"z\": 1,\n  \"mcpServers\": {\n    \"b\": {\"command\": \"keep\"}\n  }\n}\n")
    let add = ManagePlanner.addMCP("c", target: "https://example.invalid/mcp", agent: .pi, roots: h.roots)
    #expect(await h.apply(add).failure == nil)
    #expect(try SyncPlanner.read(.pi, h.roots)["c"]?.url == "https://example.invalid/mcp")

    // claude: the CLI can only remove and add, which would drop env.
    try h.write(".claude.json", #"{"mcpServers": {"e": {"command": "x", "env": {"K": "v"}}, "p": {"command": "x"}}}"#)
    let refused = ManagePlanner.editMCP("e", target: "y", agent: .claude, roots: h.roots)
    #expect(refused.steps.map(\.kind) == [.openFile(path: h.path + "/.claude.json")])
    let plain = ManagePlanner.editMCP("p", target: "y", agent: .claude, roots: h.roots)
    #expect(commands(plain) == [["claude", "mcp", "remove", "--scope", "user", "p"],
                                ["claude", "mcp", "add", "--scope", "user", "p", "--", "y"]])
    #expect(ManagePlanner.editMCP("p", target: "y --token abc", agent: .claude, roots: h.roots).steps.isEmpty)
}

@Test func jsonSettings() async throws {
    let h = try Home()
    defer { h.remove() }
    let file = "{\r\n\t\"a\": [1.50],\r\n\t\"model\": \"x\",\r\n\t\"n\": 2\r\n}\r\n"
    try h.write(".claude/settings.json", file)
    func set(_ k: String, _ v: String?) -> SyncPlan { ManagePlanner.setting(k, value: v, agent: .claude, roots: h.roots) }
    #expect(await h.apply(set("model", "y")).failure == nil)
    #expect(h.read(".claude/settings.json") == file.replacingOccurrences(of: "\"x\"", with: "\"y\""))
    #expect(await h.apply(set("flag", "true")).failure == nil)
    #expect(h.read(".claude/settings.json").contains("\"flag\": true"))
    #expect(await h.apply(set("flag", nil)).failure == nil)
    #expect(await h.apply(set("model", "x")).failure == nil)
    #expect(h.read(".claude/settings.json") == file)
    for key in ["a", "apiKey", "authToken", "permissions", "skipDangerousModePermissionPrompt", "hooks", "env"] {
        let plan = set(key, "1")
        #expect(!plan.steps.contains { if case .edit = $0.kind { true } else { false } }, "\(key)")
    }
    try h.write(".claude/settings.json", "{ nope")
    #expect(set("model", "y").steps.isEmpty)
}

@Test func tomlSettings() async throws {
    let h = try Home()
    defer { h.remove() }
    let file = "# head\nmodel = \"x\"  # why\nlist = [\n  \"a\",\n]\n\n[t]\nmodel = \"other\"\n"
    try h.write(".codex/config.toml", file)
    func set(_ k: String, _ v: String?) -> SyncPlan { ManagePlanner.setting(k, value: v, agent: .codex, roots: h.roots) }
    #expect(await h.apply(set("model", "y")).failure == nil)
    #expect(h.read(".codex/config.toml") == file.replacingOccurrences(of: "\"x\"", with: "\"y\""))
    #expect(await h.apply(set("effort", "high")).failure == nil)
    #expect(h.read(".codex/config.toml").contains("]\neffort = \"high\"\n\n[t]\n"))
    #expect(await h.apply(set("effort", nil)).failure == nil)
    #expect(h.read(".codex/config.toml") == file.replacingOccurrences(of: "\"x\"", with: "\"y\""))
    for key in ["list", "t", "approval_policy", "sandbox_mode", "notify"] {
        let plan = set(key, "never")
        #expect(!plan.steps.contains { if case .edit = $0.kind { true } else { false } }, "\(key)")
    }
}

@Test func customAgents() async throws {
    let h = try Home()
    defer { h.remove() }
    let made = ManagePlanner.newAgent("rev", description: "Reviews: code", prompt: "Line one.\nLine two.",
                                      agent: .claude, roots: h.roots)
    #expect(await h.apply(made).failure == nil)
    try h.write(".claude/agents/tooled.md", "---\nname: tooled\ndescription: >\n  Does\n  things\ntools: Read\nmodel: opus\n---\n\nBe brief.\n")
    let copy = ManagePlanner.copyAgent(h.path + "/.claude/agents/tooled.md", from: .claude, to: .codex, roots: h.roots)
    #expect(copy.gaps.contains { $0.contains("model, tools") })
    #expect(await h.apply(copy).failure == nil)
    let toml = h.read(".codex/agents/tooled.toml")
    #expect(try ManagePlanner.parse(toml, .codex, fileName: "tooled")
        == ManagePlanner.Definition(name: "tooled", description: "Does things", prompt: "Be brief.\n"))
    let back = ManagePlanner.copyAgent(h.path + "/.claude/agents/rev.md", from: .claude, to: .omp, roots: h.roots)
    #expect(await h.apply(back).failure == nil)
    #expect(h.read(".omp/agent/agents/rev.md") == h.read(".claude/agents/rev.md"))
    try h.write(".pi/agent/agents/rev.md", "mine")
    let clash = ManagePlanner.copyAgent(h.path + "/.claude/agents/rev.md", from: .claude, to: .pi, roots: h.roots)
    #expect(clash.steps.isEmpty && clash.gaps.contains { $0.contains("not overwritten") })
    let gone = ManagePlanner.removeAgent(h.path + "/.claude/agents/rev.md", agent: .claude, roots: h.roots)
    #expect(await h.apply(gone).failure == nil)
    #expect(h.read(".claude/agents/rev.md").isEmpty)
    #expect(ManagePlanner.newAgent("../x", description: "d", prompt: "p", agent: .claude, roots: h.roots).steps.isEmpty)
}

@Test func addAndUpdateSkill() async throws {
    let h = try Home()
    defer { h.remove() }
    try h.write("src/mine/SKILL.md", "v1")
    let add = ManagePlanner.addSkill(from: h.path + "/src/mine", agent: .claude, roots: h.roots)
    #expect(await h.apply(add).failure == nil)
    #expect(h.read(".claude/skills/mine/SKILL.md") == "v1")
    #expect(ManagePlanner.addSkill(from: h.path + "/src/mine", agent: .claude, roots: h.roots).steps.isEmpty)
    try h.write("src/mine/SKILL.md", "v2")
    let update = ManagePlanner.addSkill(from: h.path + "/src/mine", agent: .claude, roots: h.roots)
    #expect(update.steps.count == 2)
    #expect(await h.apply(update).failure == nil)
    #expect(h.read(".claude/skills/mine/SKILL.md") == "v2")
    #expect(ManagePlanner.addSkill(from: h.path + "/src", agent: .claude, roots: h.roots).steps.isEmpty)
}

@Test func commandHooks() async throws {
    let h = try Home()
    defer { h.remove() }
    let file = "{\n  \"model\": \"x\",\n  \"hooks\": {\n    \"Stop\": [\n      {\"hooks\": [{\"type\": \"command\", \"command\": \"mine # bratty-managed\"}]}\n    ]\n  }\n}\n"
    try h.write(".claude/settings.json", file)
    let add = ManagePlanner.addHook(event: "PreToolUse", matcher: "Bash", command: "check.sh", agent: .claude, roots: h.roots)
    #expect(add.steps.first?.summary.contains("runs: check.sh") == true)
    #expect(add.steps.first?.summary.contains("by itself") == true)
    #expect(await h.apply(add).failure == nil)
    let listed = ManagePlanner.hooks(.claude, roots: h.roots)
    #expect(listed.map(\.command) == ["check.sh", "mine # bratty-managed"])
    #expect(ManagePlanner.removeHook(listed[1], roots: h.roots).steps.isEmpty)

    let notified = ManagePlanner.addHook(event: "Notification", matcher: "", command: "n.sh", agent: .claude, roots: h.roots)
    #expect(await h.apply(notified).failure == nil)
    let copy = ManagePlanner.copyHooks(ManagePlanner.hooks(.claude, roots: h.roots), to: .codex, roots: h.roots)
    #expect(copy.gaps.contains { $0.contains("codex has no Notification event") })
    #expect(await h.apply(copy).failure == nil)
    #expect(ManagePlanner.hooks(.codex, roots: h.roots).map(\.command) == ["check.sh"])

    for entry in ManagePlanner.hooks(.claude, roots: h.roots).reversed() where !entry.isBratty {
        #expect(await h.apply(ManagePlanner.removeHook(entry, roots: h.roots)).failure == nil)
    }
    let now = try JSONSerialization.jsonObject(with: Data(h.read(".claude/settings.json").utf8)) as? [String: Any]
    #expect((now?["hooks"] as? [String: Any])?.keys.sorted() == ["Stop"])
    #expect(h.read(".claude/settings.json") == file)
    #expect(ManagePlanner.addHook(event: "Stop", matcher: "", command: "x", agent: .omp, roots: h.roots).steps.isEmpty)
}

@Test func managedByOspreyIsRefused() throws {
    let h = try Home()
    defer { h.remove() }
    try h.write("repo/osprey.json", "{}")
    try h.write("repo/settings.json", "{}")
    try FileManager.default.createDirectory(atPath: h.path + "/.claude", withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: h.path + "/.claude/settings.json",
                                               withDestinationPath: h.path + "/repo/settings.json")
    let plans = [
        ManagePlanner.setting("model", value: "y", agent: .claude, roots: h.roots),
        ManagePlanner.addHook(event: "Stop", matcher: "", command: "x", agent: .claude, roots: h.roots),
        ManagePlanner.plugin(.install, "p", agent: .claude, roots: h.roots, environment: h.env),
    ]
    for plan in plans {
        #expect(plan.steps.isEmpty && plan.gaps.contains { $0.contains("managed by osprey") })
    }
}
