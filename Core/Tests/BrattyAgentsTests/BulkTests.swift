import Foundation
import Testing
@testable import BrattyAgents

private struct Home {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-bulk-" + UUID().uuidString).path
    var env: [String: String] { ["HOME": path, "PATH": path + "/bin", "BRATTY_STATE_DIR": path + "/state"] }
    var roots: AgentRoots { AgentRoots(environment: env) }

    func write(_ rel: String, _ text: String) throws {
        let file = path + "/" + rel
        try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try text.write(toFile: file, atomically: false, encoding: .utf8)
    }
    func read(_ rel: String) -> String { (try? String(contentsOfFile: path + "/" + rel, encoding: .utf8)) ?? "" }
    func remove() { try? FileManager.default.removeItem(atPath: path) }
    func items(_ agent: AgentID, _ kind: ItemKind) -> [AgentItem] { AgentScanner.scan(agent, roots: roots).items(kind) }

    func apply(_ plan: SyncPlan) async {
        let bin = path + "/trash-" + UUID().uuidString
        let out = await SyncApplier(environment: env) {
            let to = bin + "-" + UUID().uuidString
            try FileManager.default.moveItem(atPath: $0.path, toPath: to)
            return URL(fileURLWithPath: to)
        }.apply(plan, allowOutside: true)
        #expect(out.failure == nil, "\(out.failure ?? "")")
    }

    func change(_ c: AgentChange, _ items: [AgentItem]) -> SyncPlan {
        ManagePlanner.change(c, items: items, roots: roots, environment: env)
    }
}

private let settings = """
{
  "hooks": {
    "Stop": [
      {"hooks": [{"type": "command", "command": "one"}, {"type": "command", "command": "two"}]}
    ],
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "three"}]},
      {"hooks": [{"type": "command", "command": "four"}]}
    ]
  }
}

"""

private let mcp = """
{
  "mcpServers": {
    "a": {"command": "srv", "env": {"TOKEN": "s3cretvalue"}},
    "b": {"command": "other"}
  }
}

"""

@Test func offThenOnGivesTheSameBytes() async throws {
    let h = Home()
    defer { h.remove() }
    try h.write(".claude/settings.json", settings)
    try h.write(".claude.json", mcp)
    try h.write(".omp/agent/mcp.json", mcp)
    try h.write(".claude/agents/r.md", "---\nname: r\ndescription: does r\n---\nx\n")
    try h.write(".claude/skills/real/SKILL.md", "real")
    try h.write("elsewhere/linked/SKILL.md", "linked")
    try FileManager.default.createSymbolicLink(atPath: h.path + "/.claude/skills/linked",
                                               withDestinationPath: "../../elsewhere/linked")
    #expect(h.items(.claude, .agent).first?.detail == "does r")

    let all: () -> [AgentItem] = {
        h.items(.claude, .hook) + h.items(.claude, .mcp) + h.items(.omp, .mcp).filter { $0.name == "a" }
            + h.items(.claude, .skill) + h.items(.claude, .agent)
    }
    let before = all()
    #expect(before.count == 10 && before.allSatisfy { $0.enabled == true })
    let off = h.change(.disable, before)
    // The records come before anything is taken away.
    let lastKeep = off.steps.lastIndex { if case .keep = $0.kind { true } else { false } }
    let firstOther = off.steps.firstIndex { if case .keep = $0.kind { false } else { true } }
    #expect(lastKeep! < firstOther!)
    #expect(!off.steps.map(\.summary).joined().contains("s3cretvalue"))
    await h.apply(off)
    #expect(!h.read(".claude.json").contains("srv") && !h.read(".claude/settings.json").contains("one"))
    let shelved = all()
    #expect(shelved.count == 10 && shelved.allSatisfy { $0.enabled == false }, "\(shelved)")

    await h.apply(h.change(.enable, shelved))
    #expect(h.read(".claude/settings.json") == settings)
    #expect(h.read(".claude.json") == mcp && h.read(".omp/agent/mcp.json") == mcp)
    #expect(h.read(".claude/agents/r.md").hasSuffix("x\n") && h.read(".claude/skills/real/SKILL.md") == "real")
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: h.path + "/.claude/skills/linked")
            == "../../elsewhere/linked")
    #expect(all().allSatisfy { $0.enabled == true })
}

@Test func bulkRemoveAcrossGroupsInOnePlan() async throws {
    let h = Home()
    defer { h.remove() }
    try h.write(".claude/settings.json", settings)
    try h.write(".claude/skills/a/SKILL.md", "a")
    try h.write(".claude/skills/b/SKILL.md", "b")
    let hooks = h.items(.claude, .hook).filter { ["one", "two", "three"].contains($0.detail) }
    let plan = h.change(.remove, hooks + h.items(.claude, .skill))
    #expect(plan.steps.filter { if case .edit = $0.kind { true } else { false } }.count == 1)
    await h.apply(plan)
    #expect(h.items(.claude, .hook).map(\.detail) == ["four"])
    #expect(h.items(.claude, .skill).isEmpty)
}

@Test func codexEnabledFlagAndDottedSettings() async throws {
    let h = Home()
    defer { h.remove() }
    try h.write(".codex/config.toml", "[mcp_servers.a]\ncommand = \"srv\"\n\n[plugins.\"p@m\"]\nenabled = true\n")
    await h.apply(h.change(.disable, h.items(.codex, .mcp) + h.items(.codex, .plugin)))
    #expect(h.items(.codex, .mcp).first?.enabled == false && h.items(.codex, .plugin).first?.enabled == false)
    await h.apply(ManagePlanner.editMCP("a", target: "srv --new", agent: .codex, roots: h.roots))
    #expect(h.read(".codex/config.toml").contains("args = [\"--new\"]"))
    try h.write(".claude/settings.json", "{}\n")
    await h.apply(ManagePlanner.setting("permissions.allow", value: "[\"Read\"]", agent: .claude, roots: h.roots))
    let object = try JSONSerialization.jsonObject(with: Data(h.read(".claude/settings.json").utf8)) as? [String: Any]
    #expect((object?["permissions"] as? [String: Any])?["allow"] as? [String] == ["Read"])
}

@Test func saveFileRefusesBrokenJSON() throws {
    let h = Home()
    defer { h.remove() }
    try h.write(".claude/settings.json", "{}")
    let file = h.path + "/.claude/settings.json"
    let plan = ManagePlanner.saveFile(file, old: "{}", new: "{", agent: .claude, roots: h.roots)
    #expect(plan.steps.isEmpty && !plan.gaps.isEmpty)
    #expect(try ManagePlanner.fileContents(file) == "{}")
}
