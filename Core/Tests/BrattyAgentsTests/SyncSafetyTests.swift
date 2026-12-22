import Foundation
import Testing
@testable import BrattyAgents

private struct Home {
    let url: URL
    var path: String { url.path }
    var roots: AgentRoots { AgentRoots(environment: ["HOME": path]) }
    var env: [String: String] { ["HOME": path, "PATH": path + "/bin"] }

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-safety-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func write(_ rel: String, _ text: String) throws {
        let f = url.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: f, atomically: false, encoding: .utf8)
    }

    func read(_ rel: String) -> String { (try? String(contentsOfFile: path + "/" + rel, encoding: .utf8)) ?? "" }

    func link(_ rel: String, _ destination: String) throws {
        let f = url.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: f.path, withDestinationPath: destination)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}

@Test func secretShapedArgumentsAndPathsAreGapsByNameOnly() throws {
    let h = try Home()
    defer { h.remove() }
    // Made up, not a real key; built from pieces so the commit secret scanner does not flag it.
    let token = ["Zq8fK2", "mN9xR4", "tV7wY1", "bC5dG3"].joined()
    let uuid = "3f2b9c1e-7a4d-4e8b-9c2f-1a5d6e7f8a9b"
    let short = "hunter2"
    var bad: [String: [String: Any]] = [
        "path": ["url": "https://example.invalid/s/\(token)/mcp"],
        "uuid": ["url": "https://example.invalid/\(uuid)"],
        "bare": ["command": "srv", "args": [token]],
        "joined": ["command": "srv", "args": ["--url=https://example.invalid/\(token)"]],
    ]
    let flags = [["-H", "X-Id: \(short)"], ["--header", "X-Id: \(short)"], ["--header=X-Id: \(short)"],
                 ["-HX-Id: \(short)"], ["-p", short], ["--password", short], ["--token", "-\(short)"],
                 ["--api-key", short], ["--key", short], ["-p=\(short)"], ["--password=\(short)"],
                 ["--token=\(short)"], ["--api-key=\(short)"], ["--key=\(short)"]]
    for (i, args) in flags.enumerated() { bad["f\(i)"] = ["command": "srv", "args": args] }
    let fine: [String: [String: Any]] = [
        "pkg": ["command": "npx", "args": ["-y", "@modelcontextprotocol/server-filesystem", "/Users/me/Documents"]],
        "web": ["url": "https://example.invalid/api/v1/model-context-protocol/mcp"],
        "model": ["command": "srv", "args": ["--model", "claude-3-5-sonnet-20241022"]],
    ]
    let all = bad.merging(fine) { a, _ in a }
    let json = try JSONSerialization.data(withJSONObject: ["mcpServers": all])
    try h.write(".claude.json", String(decoding: json, as: UTF8.self))
    let plan = SyncPlanner.plan(source: .claude, targets: [.codex, .omp], choices: all.keys.map { .mcp($0) }, roots: h.roots)
    let text = String(describing: plan) + plan.steps.map(\.summary).joined() + plan.gaps.joined()
    for value in [token, uuid, short] { #expect(!text.contains(value)) }
    for name in bad.keys { #expect(plan.gaps.contains { $0.hasPrefix("MCP server \(name) is not copied") }, "\(name)") }
    for name in fine.keys { #expect(!plan.gaps.contains { $0.hasPrefix("MCP server \(name) is not copied") }, "\(name)") }
}

@Test func removalSaysWhoElseReadsTheCopy() throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".agents/skills/shared/SKILL.md", "x")
    try h.write(".claude/skills/own/SKILL.md", "x")
    try h.link(".pi/agent/skills/own", h.path + "/.claude/skills/own")
    let shared = SyncPlanner.removal(of: ["shared"], from: .codex, roots: h.roots)
    #expect(shared.steps.first?.summary.contains("Also read by omp, pi") == true, "\(shared.steps)")
    let own = SyncPlanner.removal(of: ["own"], from: .claude, roots: h.roots)
    #expect(own.steps.first?.note?.contains("omp, pi") == true, "\(own.steps)")
    // Trashing pi's link leaves the folder where claude reads it.
    let link = SyncPlanner.removal(of: ["own"], from: .pi, roots: h.roots)
    #expect(link.steps.count == 1 && link.steps.first?.note == nil, "\(link.steps)")
}

@Test func editOutsideTheAgentFolderNeedsConfirmation() async throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".claude.json", #"{"mcpServers": {"one": {"command": "srv"}}}"#)
    try h.write("elsewhere/mcp.json", "{}")
    try h.write("other/mcp.json", "{}")
    try h.link(".omp/agent/mcp.json", h.path + "/elsewhere/mcp.json")
    let plan = SyncPlanner.plan(source: .claude, targets: [.omp], choices: [.mcp("one")], roots: h.roots)
    let step = try #require(plan.steps.first)
    let real = try #require(step.realPath)
    #expect(step.outsideRoot && real.hasSuffix("/elsewhere/mcp.json") && step.summary.contains(real))
    let applier = SyncApplier(environment: h.env)
    #expect(await applier.apply(plan).failure?.contains("not confirmed") == true)
    #expect(h.read("elsewhere/mcp.json") == "{}")

    // A link moved after the preview writes nothing, confirmed or not.
    try FileManager.default.removeItem(atPath: h.path + "/.omp/agent/mcp.json")
    try h.link(".omp/agent/mcp.json", h.path + "/other/mcp.json")
    #expect(await applier.apply(plan, allowOutside: true).failure?.contains("changed since") == true)
    #expect(h.read("other/mcp.json") == "{}")

    try FileManager.default.removeItem(atPath: h.path + "/.omp/agent/mcp.json")
    try h.link(".omp/agent/mcp.json", h.path + "/elsewhere/mcp.json")
    #expect(await applier.apply(plan, allowOutside: true).failure == nil)
    #expect(h.read("elsewhere/mcp.json").contains("one"))
}
