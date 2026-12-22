import Foundation
import Testing
@testable import BrattyAgents

private struct Home {
    let url: URL
    var path: String { url.path }
    var env: [String: String] { ["HOME": path, "PATH": path + "/bin"] }
    var roots: AgentRoots { AgentRoots(environment: env) }

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-sync-" + UUID().uuidString)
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

private let secret = "SUPERSECRETVALUE"

private let claudeJSON = """
{"mcpServers": {
  "local": {"command": "srv", "args": ["--port", "1"], "env": {"API_KEY": "\(secret)"}},
  "web": {"type": "http", "url": "https://example.invalid/mcp", "headers": {"Authorization": "\(secret)"}},
  "cred": {"url": "https://u:\(secret)@example.invalid/mcp"},
  "query": {"url": "https://example.invalid/mcp?k=\(secret)"},
  "flag": {"command": "srv", "args": ["--api-key", "\(secret)"]}
}}
"""

private let all: [SyncChoice] = ["local", "web", "cred", "query", "flag"].map { .mcp($0) }

@Test func secretsNeverInThePlan() throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".claude.json", claudeJSON)
    let plan = SyncPlanner.plan(source: .claude, targets: [.codex, .omp], choices: all, roots: h.roots)
    #expect(!String(describing: plan).contains(secret))
    let commands = plan.steps.compactMap { if case let .command(a) = $0.kind { a } else { nil } }
    #expect(commands == [["codex", "mcp", "add", "local", "--", "srv", "--port", "1"],
                         ["codex", "mcp", "add", "web", "--url", "https://example.invalid/mcp"]])
    #expect(plan.gaps.contains { $0.contains("API_KEY") })
    #expect(plan.gaps.contains { $0.contains("Authorization") })
    for name in ["cred", "query", "flag"] { #expect(plan.gaps.contains { $0.contains("MCP server \(name) is not copied") }) }
}

@Test func codexSourceKeepsNamesOnly() throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".codex/config.toml", """
    [mcp_servers.one]
    command = "srv"
    args = [
      "a\\tb", # c
      'd',
    ]
    env = { TOKEN = "\(secret)" }
    env_vars = ["OTHER"]
    [mcp_servers.two]
    url = "https://example.invalid/x"
    bearer_token_env_var = "BEARER"
    """)
    let read = try SyncPlanner.read(.codex, h.roots)
    #expect(read["one"]?.command == ["srv", "a\tb", "d"])
    #expect(read["one"]?.envNames == ["OTHER", "TOKEN"])
    #expect(read["two"]?.bearerEnv == "BEARER")
    #expect(!String(describing: read).contains(secret))
}

@Test func editKeepsBytesModeSymlinkAndBackup() async throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".claude.json", claudeJSON)
    let head = "{\r\n\t\"zz\" : [1.50, \"\\u0041\"],\r\n\t\"mcpServers\": {"
    let tail = "\r\n\t\t\"old\": {\"command\":\"o\"}\r\n\t}\r\n}\r\n"
    try h.write("real/mcp.json", head + tail)
    try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: h.path + "/real/mcp.json")
    try h.link(".omp/agent/mcp.json", h.path + "/real/mcp.json")
    let plan = SyncPlanner.plan(source: .claude, targets: [.omp], choices: [.mcp("local"), .mcp("web")], roots: h.roots)
    let applier = SyncApplier(environment: h.env)
    // The link leaves ~/.omp, so the real path was confirmed.
    let outcome = await applier.apply(plan, allowOutside: true)
    #expect(outcome.failure == nil && outcome.done.count == 1)
    let now = h.read("real/mcp.json")
    #expect(now.hasPrefix(head) && now.hasSuffix(tail))
    #expect(try SyncPlanner.read(.omp, h.roots).keys.sorted() == ["local", "old", "web"])
    let attrs = try FileManager.default.attributesOfItem(atPath: h.path + "/real/mcp.json")
    #expect(attrs[.posixPermissions] as? Int == 0o640)
    #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: h.path + "/.omp/agent/mcp.json")) != nil)
    let backups = try FileManager.default.contentsOfDirectory(atPath: applier.backupDirectory)
    #expect(backups.count == 1)
    let backup = try Data(contentsOf: URL(fileURLWithPath: applier.backupDirectory + "/" + backups[0]))
    #expect(backup == Data((head + tail).utf8))
}

@Test func insertIntoEmptyAndMissing() throws {
    var d = MCPDefinition()
    d.command = ["srv", "a"]
    for old in [nil, "{}", "{\"mcpServers\": {}}", "{\n  \"a\": 1\n}\n"] as [String?] {
        let new = try JSONInsert.servers([("n", d)], into: old).new
        let o = try JSONSerialization.jsonObject(with: Data(new.utf8)) as? [String: Any]
        #expect((o?["mcpServers"] as? [String: Any])?["n"] != nil)
    }
}

@Test func refusesChangedAndUnparseableAndStops() async throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".claude.json", claudeJSON)
    try h.write(".omp/agent/mcp.json", "{}")
    try h.write(".pi/agent/mcp.json", "{ nope")
    let plan = SyncPlanner.plan(source: .claude, targets: [.omp, .pi], choices: [.mcp("local")], roots: h.roots)
    #expect(plan.steps.count == 1)
    #expect(plan.gaps.contains { $0.hasPrefix("pi: ") && $0.contains("cannot be read") })
    try h.write(".omp/agent/mcp.json", "{\"x\": 1}")
    var two = plan
    two.add(.omp, .command(["never"]))
    let outcome = await SyncApplier(environment: h.env).apply(two)
    #expect(outcome.failure?.contains("changed since") == true)
    #expect(outcome.done.isEmpty && outcome.notRun.count == 1)
    #expect(h.read(".omp/agent/mcp.json") == "{\"x\": 1}")
}

@Test func ospreyIsReadOnly() throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".claude.json", claudeJSON)
    try h.write(".claude/skills/s/SKILL.md", "x")
    try h.write("repo/osprey.json", "{}")
    // A directory link with no mcp.json yet, and a dangling file link.
    try h.link(".omp/agent", h.path + "/repo")
    try h.link(".pi/agent/mcp.json", h.path + "/repo/absent.json")
    try h.link(".pi/agent/skills", h.path + "/repo")
    let plan = SyncPlanner.plan(source: .claude, targets: [.omp, .pi], choices: [.mcp("local"), .skill("s")], roots: h.roots)
    // omp reads claude's skills itself.
    #expect(plan.steps.isEmpty, "\(plan.steps)")
    #expect(plan.gaps.filter { $0.contains("managed by osprey, change it there") }.count == 3)
    try h.write("repo/mine/SKILL.md", "x")
    let removal = SyncPlanner.removal(of: ["mine"], from: .pi, roots: h.roots)
    #expect(removal.steps.isEmpty && removal.gaps.contains { $0.contains("managed by osprey") })
}

@Test func skillsCopyConflictAndLinks() async throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".claude/skills/new/SKILL.md", "n")
    try h.write(".claude/skills/new/a/b.txt", "b")
    try h.link(".claude/skills/new/inside", "a/b.txt")
    try h.write(".claude/skills/clash/SKILL.md", "mine")
    try h.write(".agents/skills/clash/SKILL.md", "theirs")
    try h.write(".claude/skills/out/SKILL.md", "o")
    try h.write("elsewhere", "e")
    try h.link(".claude/skills/out/leak", "../../../elsewhere")
    let plan = SyncPlanner.plan(source: .claude, targets: [.codex, .omp],
                                choices: [.skill("new"), .skill("clash"), .skill("out")], roots: h.roots)
    #expect(plan.steps.map(\.kind) == [.copy(from: h.path + "/.claude/skills/new", to: h.path + "/.agents/skills/new")])
    #expect(plan.gaps.contains { $0.contains("different skill named clash") })
    #expect(plan.gaps.contains { $0.contains("out is not copied") })
    #expect(plan.gaps.contains { $0.hasPrefix("omp: already reads skill new") })
    let outcome = await SyncApplier(environment: h.env).apply(plan)
    #expect(outcome.failure == nil)
    #expect(h.read(".agents/skills/new/inside") == "b")
    #expect(h.read(".agents/skills/clash/SKILL.md") == "theirs")
    // A second apply finds the folder there and overwrites nothing.
    #expect(await SyncApplier(environment: h.env).apply(plan).failure != nil)

    let removal = SyncPlanner.removal(of: ["new"], from: .claude, roots: h.roots)
    let bin = h.path + "/trashed"
    let trashed = await SyncApplier(environment: h.env) {
        try FileManager.default.moveItem(atPath: $0.path, toPath: bin)
        return URL(fileURLWithPath: bin)
    }.apply(removal)
    #expect(trashed.failure == nil && h.read("trashed/SKILL.md") == "n")
}

@Test func settingsAndUnconvertible() throws {
    let h = try Home()
    defer { h.remove() }
    let plan = SyncPlanner.plan(source: .claude, targets: [.omp, .codex],
                                choices: [.setting(key: "theme", value: "dark"), .setting(key: "x.y", value: nil),
                                          .plugin("p"), .hook("Stop|0|0"), .agent("rev")], roots: h.roots)
    #expect(Array(plan.steps.map(\.kind).prefix(2)) == [.command(["omp", "config", "set", "theme", "dark"]),
                                                        .command(["omp", "config", "reset", "x.y"])])
    // codex has a top-level key editor; a dotted key is left to the user.
    #expect(plan.steps.count == 3 && plan.steps.last?.summary.contains("theme: not set") == true)
    #expect(plan.gaps.contains { $0.contains("only a top-level key") })
    #expect(plan.gaps.contains { $0.contains("cannot be converted") })
    #expect(plan.gaps.contains { $0.contains("Custom agent rev was not found") })
}
