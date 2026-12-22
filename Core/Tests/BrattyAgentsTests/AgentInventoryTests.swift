import Foundation
import Testing
@testable import BrattyAgents

private struct Home {
    let url: URL
    var path: String { url.path }
    var roots: AgentRoots { AgentRoots(environment: ["HOME": path]) }

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-agents-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func write(_ rel: String, _ text: String) throws {
        let f = url.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: f, atomically: true, encoding: .utf8)
    }

    func link(_ rel: String, to target: String) throws {
        let f = url.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: f.path, withDestinationPath: path + "/" + target)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}

private let secret = "SUPERSECRETVALUE"

private func fixture() throws -> Home {
    let h = try Home()
    try h.write(".claude/settings.json", """
    {"enabledPlugins": {"a@m": true, "b@m": false}, "env": {"X": "\(secret)"},
     "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "x --token=\(secret)"}]}], "PreToolUse": []}}
    """)
    try h.write(".claude.json", """
    {"mcpServers": {"one": {"command": "srv", "args": ["--token=\(secret)"], "env": {"API_KEY": "\(secret)"}},
                    "two": {"url": "https://u:\(secret)@example.invalid", "headers": {"Authorization": "\(secret)"}}}}
    """)
    try h.write(".claude/agents/rev.md", "x")
    try h.write(".claude/skills/s1/SKILL.md", "x")
    try h.write(".codex/config.toml", """
    model = "m" # comment
    notify = [
      "a", # inside
      'b',
    ]
    prompt = \"\"\"
    [mcp_servers.fake]
    \"\"\"
    [mcp_servers.one]
    command = "srv"
    args = ["--token=\(secret)"]
    env = { TOKEN = "\(secret)" }
    [mcp_servers."two".http_headers]
    Authorization = "\(secret)"
    [plugins."p@m"]
    enabled = false
    [[hooks.Stop]]
    [hooks.state."x"]
    trusted_hash = "h"
    """)
    try h.write(".codex/hooks.json", #"{"hooks": {"SessionStart": []}}"#)
    try h.write(".codex/agents/a.toml", "name = 'a'")
    try h.write(".omp/agent/config.yml", "theme: dark\nmodelRoles:\n  default: x\nlist:\n- a\n")
    try h.write(".omp/agent/mcp.json", #"{"mcpServers": {"o": {}}, "disabledServers": ["o"]}"#)
    try h.write(".omp/plugins/omp-plugins.lock.json", #"{"plugins": {"op": {"enabled": false}}}"#)
    try h.write(".omp/agent/hooks/pre/guard.ts", "x")
    try h.write(".pi/agent/settings.json", #"{"packages": ["npm:pkg"]}"#)
    return h
}

private func names(_ i: AgentInventory, _ k: ItemKind) -> [String] { i.items(k).map(\.name) }

@Test func countsAndNoSecretValues() throws {
    let h = try fixture()
    defer { h.remove() }
    let c = AgentScanner.scan(.claude, roots: h.roots)
    #expect(c.issues.isEmpty)
    #expect(names(c, .mcp) == ["one", "two"])
    #expect(names(c, .plugin) == ["a@m", "b@m"])
    #expect(c.items(.plugin).map(\.enabled) == [true, false])
    #expect(names(c, .hook) == ["Stop"])
    #expect(names(c, .agent) == ["rev"])
    #expect(names(c, .skill) == ["s1"])
    #expect(c.items(.mcp).map(\.keys) == [["API_KEY"], ["Authorization"]])

    let x = AgentScanner.scan(.codex, roots: h.roots)
    #expect(x.issues.isEmpty)
    #expect(names(x, .mcp) == ["one", "two"])
    #expect(x.items(.mcp).map(\.keys) == [["TOKEN"], ["Authorization"]])
    #expect(x.items(.plugin).map(\.enabled) == [false])
    #expect(names(x, .hook) == ["Stop"])
    #expect(names(x, .agent) == ["a"])

    let o = AgentScanner.scan(.omp, roots: h.roots)
    #expect(o.issues.isEmpty)
    #expect(o.items(.settings).first?.keys == ["theme", "modelRoles", "list"])
    #expect(o.items(.mcp).map(\.enabled) == [false])
    #expect(names(o, .plugin) == ["op"])
    #expect(names(o, .hook) == ["pre/guard"])

    #expect(names(AgentScanner.scan(.pi, roots: h.roots), .plugin) == ["npm:pkg"])
    for i in [c, x, o] {
        #expect(!String(describing: i).contains(secret))
        #expect(!String(reflecting: i).contains(secret))
    }
}

@Test func symlinksKnowTheirTarget() throws {
    let h = try Home()
    defer { h.remove() }
    try h.write("repo/osprey.json", "{}")
    try h.write("repo/assets/skills/s/SKILL.md", "x")
    try h.write("elsewhere/settings.json", "{}")
    try h.write(".claude/agents/plain.md", "x")
    try h.link(".claude/skills", to: "repo/assets/skills")
    try h.link(".claude/settings.json", to: "elsewhere/settings.json")
    let i = AgentScanner.scan(.claude, roots: h.roots)
    let skill = try #require(i.items(.skill).first)
    #expect(skill.isSymlink && skill.linkTarget != nil)
    let settings = try #require(i.items(.settings).first)
    #expect(settings.isSymlink && settings.linkTarget != nil)
    let plain = try #require(i.items(.agent).first)
    #expect(!plain.isSymlink && plain.linkTarget == nil)
}

@Test func environmentOverrides() throws {
    let h = try Home()
    defer { h.remove() }
    try h.write("cc/.claude.json", #"{"mcpServers": {"here": {}}}"#)
    try h.write("cx/config.toml", "[mcp_servers.there]\n")
    let roots = AgentRoots(environment: ["HOME": h.path, "CLAUDE_CONFIG_DIR": h.path + "/cc", "CODEX_HOME": h.path + "/cx"])
    #expect(names(AgentScanner.scan(.claude, roots: roots), .mcp) == ["here"])
    #expect(names(AgentScanner.scan(.codex, roots: roots), .mcp) == ["there"])
}

@Test func unparseableIsAnIssue() throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".claude/settings.json", "{\(secret)")
    try h.write(".codex/config.toml", "[mcp_servers.a]\nx = \(secret)\n")
    try h.write(".omp/agent/config.yml", "a: &anchor \(secret)\n")
    try h.link(".pi/agent/settings.json", to: "missing")
    for agent in AgentID.allCases {
        let i = AgentScanner.scan(agent, roots: h.roots)
        #expect(i.issues.count == 1, "\(agent)")
        #expect(i.items.isEmpty, "\(agent)")
        #expect(!String(describing: i).contains(secret))
    }
    for bad in ["x = \"open", "[a", "x = [1", "x = { a = }", "= 1"] {
        #expect(throws: Unreadable.self) { try MiniTOML.read(bad) }
    }
    for bad in ["  a: 1", "a: [1,", "just text", "a: 1\n  b: 2"] {
        #expect(throws: Unreadable.self) { try MiniYAML.topKeys(bad) }
    }
}

@Test func argv() throws {
    #expect(try AgentCommand.argv(.addStdio(name: "n", command: ["npx", "-y", "s"]), agent: .claude)
        == ["claude", "mcp", "add", "--scope", "user", "n", "--", "npx", "-y", "s"])
    #expect(try AgentCommand.argv(.addHTTP(name: "n", url: "https://h.invalid/mcp"), agent: .claude)
        == ["claude", "mcp", "add", "--scope", "user", "--transport", "http", "n", "https://h.invalid/mcp"])
    #expect(try AgentCommand.argv(.addStdio(name: "n", command: ["s"]), agent: .codex)
        == ["codex", "mcp", "add", "n", "--", "s"])
    #expect(try AgentCommand.argv(.addHTTP(name: "n", url: "https://h.invalid"), agent: .codex)
        == ["codex", "mcp", "add", "n", "--url", "https://h.invalid"])
    #expect(try AgentCommand.argv(.removeMCP(name: "n"), agent: .claude) == ["claude", "mcp", "remove", "--scope", "user", "n"])
    #expect(try AgentCommand.argv(.removeMCP(name: "n"), agent: .codex) == ["codex", "mcp", "remove", "n"])
    #expect(try AgentCommand.argv(.setPlugin(name: "p@m", enabled: false), agent: .claude)
        == ["claude", "plugin", "disable", "--scope", "user", "p@m"])
    #expect(try AgentCommand.argv(.setPlugin(name: "p", enabled: true), agent: .omp) == ["omp", "plugin", "enable", "p"])
    #expect(throws: AgentCommandError.self) { try AgentCommand.argv(.removeMCP(name: "--all"), agent: .claude) }
    #expect(throws: AgentCommandError.self) { try AgentCommand.argv(.removeMCP(name: "n"), agent: .pi) }
    #expect(throws: AgentCommandError.self) { try AgentCommand.argv(.addHTTP(name: "n", url: "https://u:p@h.invalid"), agent: .codex) }
    #expect(try AgentCommand.words(#"a "b c" 'd' e\ f """#) == ["a", "b c", "d", "e f", ""])
    #expect(throws: AgentCommandError.self) { try AgentCommand.words("a \"b") }
}

@Test func maskingAndRunner() async throws {
    for s in ["API_KEY=\(secret)", "https://u:\(secret)@h.invalid", "https://h.invalid/?key=\(secret)",
              "Authorization: Bearer \(secret)", #""token": "\#(secret)""#] {
        #expect(!AgentSecrets.mask(s).contains(secret), "\(s)")
    }
    #expect(!AgentCommand.display(["x", "--api-key", secret]).contains(secret))
    let ok = await AgentRunner.run(["echo", "TOKEN=\(secret)"], environment: ["PATH": "/bin"])
    #expect(ok.status == 0 && !ok.output.contains(secret))
    let slow = await AgentRunner.run(["sleep", "30"], environment: ["PATH": "/bin"], timeout: 0.2)
    #expect(slow.status == nil)
}
