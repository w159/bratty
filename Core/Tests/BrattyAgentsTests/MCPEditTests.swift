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

@Test func mcpEditNeverShowsTheOldSecret() throws {
    let home = try makeHome(args: "--token=" + secret)
    defer { try? FileManager.default.removeItem(at: home) }
    let env = ["HOME": home.path, "PATH": home.path + "/bin"]
    let plan = ManagePlanner.editMCP("p", target: "new", agent: .claude, roots: AgentRoots(environment: env))
    #expect(!plan.steps.contains { if case .command = $0.kind { true } else { false } })
    #expect(!(plan.gaps + plan.steps.map(\.summary)).joined().contains(secret))
}
