import Foundation
import Testing
@testable import BrattyAgents

private var fm: FileManager { .default }

/// A made-up library and agent homes below one temp folder.
private struct World {
    let home: String
    let root: String
    let roots: AgentRoots
    var library: AgentLibrary { AgentLibrary(root: root) }
    let applier: SyncApplier

    init(targets: String = #""claude": {"enabled": true}, "codex": {"enabled": true}, "copilot": {"enabled": true}"#,
         agents: Int = 3) throws {
        home = resolve(NSTemporaryDirectory()) + "/bratty-lib-" + UUID().uuidString
        root = home + "/library"
        roots = AgentRoots(environment: ["HOME": home])
        let bin = home + "/trash"
        applier = SyncApplier(environment: ["HOME": home]) { url in
            try fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
            let to = URL(fileURLWithPath: bin + "/" + UUID().uuidString)
            try fm.moveItem(at: url, to: to)
            return to
        }
        let names = (0..<agents).map { "agent\($0)" }
        try write("library/osprey.json", "{\n  \"keep\": [1,   2],\n  \"targets\": {\(targets)}\n}\n")
        let entries = names.map { #"{"id": "\#($0)", "source": "agents/\#($0).md"}"# }.joined(separator: ",\n    ")
        try write("library/registry/active.json", "{\n  \"agents\": [\n    \(entries)\n  ],\n  \"skills\": [],\n  \"extra\": true\n}\n")
        for n in names { try write("library/assets/agents/\(n).md", "---\ndescription: does \(n)\n---\nBody \"\"\" of \(n)\n") }
    }

    func write(_ path: String, _ text: String) throws {
        let full = home + "/" + path
        try fm.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: full, atomically: true, encoding: .utf8)
    }

    func read(_ path: String) -> String { (try? String(contentsOfFile: home + "/" + path, encoding: .utf8)) ?? "" }

    @discardableResult
    func apply(_ plan: SyncPlan) async -> SyncOutcome {
        let out = await applier.apply(plan)
        #expect(out.failure == nil)
        return out
    }
}

private let agent1 = LibraryID(kind: .agent, name: "agent1")

@Test func libraryRemoveForOneAgentStaysRemoved() async throws {
    let w = try World(agents: 30)
    await w.apply(w.library.sync(roots: w.roots))
    #expect(w.library.sync(roots: w.roots).steps.isEmpty)
    let original = w.read("library/assets/agents/agent1.md")
    #expect(w.library.owner(of: w.home + "/.claude/agents/agent1.md") == agent1)
    #expect(w.library.owner(of: w.home + "/.codex/agents/agent1.toml") == agent1)

    let off = w.library.setActive([agent1], on: false, targets: [.claude], roots: w.roots)
    await w.apply(off)
    #expect(!exists(w.home + "/.claude/agents/agent1.md"))
    #expect(exists(w.home + "/.codex/agents/agent1.toml"))
    #expect(exists(w.home + "/.copilot/agents/agent1.agent.md"))
    #expect(w.read("library/assets/agents/agent1.md") == original)
    let config = w.read("library/osprey.json")
    #expect(config.contains("\"keep\": [1,   2]") && config.contains("agentAllowlist") && !config.contains("\"agent1\""))
    #expect(w.read("library/registry/active.json").contains("\"agent1\""))
    #expect(w.library.sync(roots: w.roots).steps.isEmpty)
    #expect(w.library.setActive([agent1], on: false, targets: [.claude], roots: w.roots).steps.isEmpty)
    let item = w.library.items(roots: w.roots).first { $0.id == agent1 }
    #expect(item?.states[.claude] == .off && item?.states[.codex] == .on && item?.states[.pi] == .unsupported)

    await w.apply(w.library.setActive([agent1], on: true, targets: [.claude], roots: w.roots))
    #expect(resolve(w.home + "/.claude/agents/agent1.md") == w.root + "/assets/agents/agent1.md")
}

@Test func libraryRendersAndKeepsHandEdits() async throws {
    let w = try World()
    await w.apply(w.library.sync(roots: w.roots))
    let toml = w.read(".codex/agents/agent0.toml")
    #expect(toml.hasPrefix("name = \"agent0\"\ndescription = \"does agent0\"\n") && toml.contains("Body \\\"\\\"\\\" of"))
    #expect(w.read(".copilot/agents/agent0.agent.md").hasPrefix("---\nname: Agent0\ndescription: does agent0\n---\n"))
    try w.write(".codex/agents/agent1.toml", "mine\n")
    let off = w.library.setActive([agent1], on: false, targets: [.codex], roots: w.roots)
    await w.apply(off)
    #expect(w.read(".codex/agents/agent1.toml") == "mine\n")
    #expect(off.gaps.contains { $0.contains("changed by hand") })
}

@Test func librarySplitsAWholeFolderLink() async throws {
    let w = try World()
    try fm.createDirectory(atPath: w.home + "/.claude", withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: w.home + "/.claude/agents", withDestinationPath: w.root + "/assets/agents")
    await w.apply(w.library.setActive([agent1], on: false, targets: [.claude], roots: w.roots))
    #expect(!isLink(w.home + "/.claude/agents"))
    #expect(isLink(w.home + "/.claude/agents/agent0.md") && !exists(w.home + "/.claude/agents/agent1.md"))
    #expect(exists(w.root + "/assets/agents/agent1.md"))
}

@Test func libraryMergesMCPAddOnly() async throws {
    let w = try World()
    try w.write("library/assets/mcp/mcp.json",
                #"{"mcpServers": {"docs": {"command": "npx", "args": ["x"], "env": {"KEY": "${KEY}"}}}}"#)
    try w.write(".codex/config.toml", "model = \"m\"\n")
    try w.write(".copilot/mcp-config.json", "{\n  \"mcpServers\": {\"mine\": {\"command\": \"a\"}}\n}\n")
    let id = LibraryID(kind: .mcp, name: "docs")
    await w.apply(w.library.sync(roots: w.roots))
    #expect(w.read(".codex/config.toml").contains("[mcp_servers.docs]") && w.read(".copilot/mcp-config.json").contains("${KEY}"))
    #expect(w.library.sync(roots: w.roots).steps.isEmpty)
    await w.apply(w.library.setActive([id], on: false, targets: [.codex, .copilot], roots: w.roots))
    #expect(w.read(".codex/config.toml").contains("model = \"m\"") && !w.read(".codex/config.toml").contains("docs"))
    #expect(w.read(".copilot/mcp-config.json").contains("mine") && !w.read(".copilot/mcp-config.json").contains("docs"))
    #expect(w.read(".claude/mcp/mcp.json").contains("docs"))
    #expect(w.library.sync(roots: w.roots).steps.isEmpty)
    // Changed by hand: said, and left.
    try w.write(".claude/mcp/mcp.json", "{\"mcpServers\": {\"docs\": {\"command\": \"other\"}}}")
    let plan = w.library.setActive([id], on: false, targets: [.claude], roots: w.roots)
    await w.apply(plan)
    #expect(w.read(".claude/mcp/mcp.json").contains("other") && plan.gaps.contains { $0.contains("by hand") })
}

@Test func libraryPutsTheListBackWhenTheHomeFails() async throws {
    let w = try World()
    await w.apply(w.library.sync(roots: w.roots))
    let before = w.read("library/osprey.json")
    let plan = w.library.setActive([agent1], on: false, targets: [.claude], roots: w.roots)
    // The link changes after the preview.
    try fm.removeItem(atPath: w.home + "/.claude/agents/agent1.md")
    try w.write(".claude/agents/agent1.md", "new")
    let out = await w.applier.apply(plan)
    #expect(out.failure?.contains("was put back") == true)
    #expect(w.read("library/osprey.json") == before)
}

@Test func libraryBrokenRegistryAndEmptyConfig() throws {
    let w = try World()
    try w.write("library/registry/active.json", "{")
    let plan = w.library.sync(roots: w.roots)
    #expect(plan.steps.isEmpty && !plan.gaps.isEmpty && !w.library.problems(roots: w.roots).isEmpty)
    try w.write("library/osprey.json", "{}")
    try fm.removeItem(atPath: w.root + "/registry")
    #expect(AgentLibrary.locate(roots: w.roots) == nil)
    #expect(w.library.owner(of: w.root + "/assets/agents/agent0.md") == nil)
}

@Test func libraryCreateLocateAddDelete() async throws {
    let w = try World()
    let new = w.home + "/new"
    try fm.createDirectory(atPath: w.home + "/.claude", withIntermediateDirectories: true)
    await w.apply(AgentLibrary.create(at: new, roots: w.roots))
    try AgentLibrary.choose(new, roots: w.roots)
    let library = try #require(AgentLibrary.locate(roots: w.roots))
    #expect(library.root == new)
    try w.write(".claude/skills/s/SKILL.md", "skill")
    await w.apply(library.add(from: w.home + "/.claude/skills/s", kind: .skill, targets: [.claude], roots: w.roots))
    #expect(isLink(w.home + "/.claude/skills/s") && w.read(".claude/skills/s/SKILL.md") == "skill")
    #expect(library.sync(roots: w.roots).steps.isEmpty)
    await w.apply(library.delete([LibraryID(kind: .skill, name: "s")], roots: w.roots))
    #expect(!exists(w.home + "/.claude/skills/s") && !exists(new + "/assets/skills/s"))
    #expect(library.items(roots: w.roots).isEmpty)
}
