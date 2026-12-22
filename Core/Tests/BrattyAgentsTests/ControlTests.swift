import Foundation
import Testing
@testable import BrattyAgents

// Everything an agent has is changed from Bratty, also when it is a link into another folder.

@Test func linkedItemsAreControlledByBratty() async throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("bratty-control-" + UUID().uuidString).path
    defer { try? fm.removeItem(atPath: home) }
    for dir in ["/repo/agents", "/repo/skills/s", "/.claude/agents", "/.claude/skills"] {
        try fm.createDirectory(atPath: home + dir, withIntermediateDirectories: true)
    }
    func put(_ rel: String, _ text: String) throws { try text.write(toFile: home + rel, atomically: false, encoding: .utf8) }
    try put("/repo/osprey.json", "{}")
    try put("/repo/agents/a.md", "---\nname: a\ndescription: d\n---\nprompt\n")
    try put("/repo/skills/s/SKILL.md", "---\nname: s\ndescription: d\n---\n")
    try put("/repo/settings.json", "{\n  \"model\": \"x\"\n}\n")
    for rel in ["/agents/a.md", "/skills/s", "/settings.json"] {
        try fm.createSymbolicLink(atPath: home + "/.claude" + rel, withDestinationPath: home + "/repo" + rel)
    }
    let env = ["HOME": home, "PATH": home + "/bin", "BRATTY_STATE_DIR": home + "/state"]
    let roots = AgentRoots(environment: env)
    let applier = SyncApplier(environment: env) {
        let to = home + "/trash-" + UUID().uuidString
        try FileManager.default.moveItem(atPath: $0.path, toPath: to)
        return URL(fileURLWithPath: to)
    }

    let setting = await applier.apply(ManagePlanner.setting("model", value: "y", agent: .claude, roots: roots), allowOutside: true)
    #expect(setting.failure == nil && setting.done.count == 1, "linked settings file was not changed by Bratty")
    #expect((try? String(contentsOfFile: home + "/repo/settings.json", encoding: .utf8)) == "{\n  \"model\": \"y\"\n}\n")

    let agent = await applier.apply(ManagePlanner.removeAgent(home + "/.claude/agents/a.md", agent: .claude, roots: roots), allowOutside: true)
    let skill = await applier.apply(SyncPlanner.removal(of: ["s"], from: .claude, roots: roots), allowOutside: true)
    #expect(agent.failure == nil && agent.done.count == 1, "linked agent was not removed by Bratty")
    #expect(skill.failure == nil && skill.done.count == 1, "linked skill was not removed by Bratty")
    // Only the links went: what they point to stays.
    #expect(!exists(home + "/.claude/agents/a.md") && !exists(home + "/.claude/skills/s"))
    #expect(exists(home + "/repo/agents/a.md") && exists(home + "/repo/skills/s/SKILL.md"))
}
