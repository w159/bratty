import Foundation
import Testing
@testable import BrattyAgents

private let secret = "SUPERSECRETVALUE"

/// A temp HOME with one server `p` for claude and codex.
private func makeHome(args: String = "a b") throws -> URL {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-mcpedit-" + UUID().uuidString)
    for dir in ["bin", ".codex"] {
        try FileManager.default.createDirectory(at: home.appendingPathComponent(dir), withIntermediateDirectories: true)
    }
    try #"{"mcpServers": {"p": {"command": "old", "args": ["\#(args)"]}}}"#
        .write(to: home.appendingPathComponent(".claude.json"), atomically: false, encoding: .utf8)
    try "[mcp_servers.p]\ncommand = \"old\"\nargs = [\"\(args)\"]\n"
        .write(to: home.appendingPathComponent(".codex/config.toml"), atomically: false, encoding: .utf8)
    return home
}

/// The fake CLI logs each call; its `add` fails the first `failures` times.
private func editWithFailingAdd(_ agent: AgentID, failures: Int) async throws -> (calls: [String], failure: String) {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(at: home) }
    let cli = home.appendingPathComponent("bin/" + agent.rawValue)
    try """
        #!/bin/sh
        echo "$@" >> "$HOME/calls"
        [ "$2" = add ] || exit 0
        n=$(/bin/cat "$HOME/adds" 2>/dev/null || echo 0)
        echo $((n + 1)) > "$HOME/adds"
        [ "$n" -ge \(failures) ] || { echo boom; exit 1; }

        """.write(to: cli, atomically: false, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
    let env = ["HOME": home.path, "PATH": home.path + "/bin"]
    let plan = ManagePlanner.editMCP("p", target: "new", agent: agent, roots: AgentRoots(environment: env))
    let outcome = await SyncApplier(environment: env).apply(plan)
    let calls = (try? String(contentsOfFile: home.path + "/calls", encoding: .utf8)) ?? ""
    return (calls.split(separator: "\n").map(String.init), outcome.failure ?? "")
}

@Test(arguments: [AgentID.claude, .codex]) func failedMCPEditPutsTheServerBack(_ agent: AgentID) async throws {
    let scope = agent == .claude ? "--scope user " : ""
    let r = try await editWithFailingAdd(agent, failures: 1)
    #expect(r.calls == ["mcp remove \(scope)p", "mcp add \(scope)p -- new", "mcp add \(scope)p -- old a b"])
    #expect(r.failure.contains("boom"))
    #expect(r.failure.contains("p was put back as it was."))
}

@Test(arguments: [AgentID.claude, .codex]) func failedMCPRestoreShowsTheCommand(_ agent: AgentID) async throws {
    let scope = agent == .claude ? "--scope user " : ""
    let r = try await editWithFailingAdd(agent, failures: 99)
    #expect(r.calls.count == 3)
    #expect(r.failure.contains("Putting p back failed too"))
    #expect(r.failure.contains("\(agent.rawValue) mcp add \(scope)p -- old 'a b'"))
}

@Test func mcpEditRefusedWhenTheOriginalCannotBeShown() throws {
    let home = try makeHome(args: "--token=" + secret)
    defer { try? FileManager.default.removeItem(at: home) }
    let env = ["HOME": home.path, "PATH": home.path + "/bin"]
    let plan = ManagePlanner.editMCP("p", target: "new", agent: .claude, roots: AgentRoots(environment: env))
    #expect(!plan.steps.contains { if case .command = $0.kind { true } else { false } })
    #expect(!(plan.gaps + plan.steps.map(\.summary)).joined().contains(secret))
}
