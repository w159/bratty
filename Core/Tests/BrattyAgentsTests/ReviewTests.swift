import Foundation
import Testing
@testable import BrattyAgents

private struct Home {
    let url: URL
    var path: String { url.path }
    var env: [String: String] { ["HOME": path, "PATH": path + "/bin"] }
    var roots: AgentRoots { AgentRoots(environment: env) }

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-review-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func write(_ rel: String, _ text: String) throws {
        let f = url.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: f, atomically: false, encoding: .utf8)
    }

    func read(_ rel: String) -> String { (try? String(contentsOfFile: path + "/" + rel, encoding: .utf8)) ?? "" }
    func remove() { try? FileManager.default.removeItem(at: url) }

    func link(_ rel: String, _ destination: String) throws {
        let f = url.appendingPathComponent(rel)
        for dir in [f.deletingLastPathComponent().path, path + "/" + destination] {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(atPath: f.path, withDestinationPath: path + "/" + destination)
    }

    /// A CLI that records its arguments in `calls`.
    func fake(_ name: String) throws {
        try write("bin/" + name, "#!/bin/sh\necho \"$@\" >> \"$HOME/calls\"\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path + "/bin/" + name)
    }

    /// `lost`: the Trash does not say where the item went.
    func applier(lost: Bool = false) -> SyncApplier {
        let bin = path + "/trash-"
        return SyncApplier(environment: env) {
            let to = URL(fileURLWithPath: bin + UUID().uuidString)
            try FileManager.default.moveItem(at: $0, to: to)
            return lost ? nil : to
        }
    }

    var backups: [String] {
        let dir = path + "/Library/Application Support/bratty/sync-pristine"
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).map {
            (try? String(contentsOfFile: dir + "/" + $0, encoding: .utf8)) ?? ""
        }
    }
}

private let token = ["Zq8fK2", "mN9xR4", "tV7wY1", "bC5dG3"].joined()
private let short = ["hun", "ter2"].joined()

private func commands(_ plan: SyncPlan) -> [[String]] {
    plan.steps.compactMap { if case let .command(a) = $0.kind { a } else { nil } }
}

private func says(_ plan: SyncPlan, _ text: String) -> Bool { plan.gaps.contains { $0.contains(text) } }

// 1

@Test(arguments: ["env", "headers", "bearerTokenEnv"])
func ompEditAndReplaceSayWhereCredentialsGo(_ field: String) throws {
    let h = try Home()
    defer { h.remove() }
    let value = field == "bearerTokenEnv" ? "\"MY_VAR\"" : "{\"K\": \"v\"}"
    for agent in [AgentID.omp, .pi] {
        try h.write(".\(agent.rawValue)/agent/mcp.json", "{\"mcpServers\": {\"s\": {\"command\": \"old\", \"\(field)\": \(value)}}}")
        try h.write(".claude.json", #"{"mcpServers": {"s": {"url": "https://example.invalid/new"}}}"#)
        let edit = ManagePlanner.editMCP("s", target: "new", agent: agent, roots: h.roots)
        #expect(says(edit, "keeps"), "\(edit.gaps)")
        let replace = SyncPlanner.plan(source: .claude, targets: [agent], choices: [.mcp("s")], replace: true, roots: h.roots)
        #expect(says(replace, "keeps"), "\(replace.gaps)")
    }
}

// 2

@Test func hookSecretsAreHiddenAndNotCopied() throws {
    let h = try Home()
    defer { h.remove() }
    let bad = [
        "curl --token \(short) https://example.invalid",
        "curl -u admin:\(short) https://example.invalid",
        "curl -uadmin:\(short) https://example.invalid",
        "curl https://hooks.example.invalid/services/T0000/B0000/\(token)",
        "sh -c 'srv --token \(short)'",
        "curl --token $(echo \(short)) https://example.invalid",
        "curl -su admin:\(short) https://example.invalid",
        "curl -sSu admin:\(short) https://example.invalid",
        "curl -fsSu admin:\(short) https://example.invalid",
        "curl -sU admin:\(short) https://example.invalid",
        "curl -su admin:12345 https://example.invalid",
    ] + [";true", "&&true", "||true", "|cat", "&", ">/dev/null", "</dev/null"].map {
        "curl https://hooks.example.invalid/services/T0000/B0000/\(token)" + $0
    } + [
        "x=$(curl https://hooks.example.invalid/services/T0000/B0000/\(token))",
        "(curl https://hooks.example.invalid/services/T0000/B0000/\(token))",
        "x=`curl https://hooks.example.invalid/services/T0000/B0000/\(token)`",
    ]
    let fine = [
        "say done", "mkdir -p /tmp/x", "curl --token \"$(cat ~/.config/t)\" https://example.invalid",
        "curl -u \"me:$PASS\" https://example.invalid",
        "srv --token \"$(security find-generic-password -w -s name)\"",
        "docker run -u 1000:1000 alpine", "curl -su \"me:$PASS\" https://example.invalid",
        "x=$(cat ~/.config/t);echo done", "curl -d @- https://example.invalid</tmp/x&&say done",
    ]
    let all = bad + fine
    let hooks = all.map { ["hooks": [["type": "command", "command": $0]]] }
    let json = try JSONSerialization.data(withJSONObject: ["hooks": ["Stop": hooks]])
    try h.write(".claude/settings.json", String(decoding: json, as: UTF8.self))
    let listed = ManagePlanner.hooks(.claude, roots: h.roots)
    #expect(listed.prefix(bad.count).allSatisfy { $0.command == "(hidden: may hold a secret)" }, "\(listed.map(\.command))")
    #expect(listed.dropFirst(bad.count).map(\.command) == fine)
    let shown = String(describing: AgentOverview.read(roots: h.roots).rows)
    let copy = ManagePlanner.copyHooks(Array(listed.prefix(bad.count)), to: .codex, roots: h.roots)
    #expect(says(copy, "plain text"))
    for value in [short, token] {
        #expect(!shown.contains(value))
        #expect(!copy.gaps.joined().contains(value))
        #expect(!copy.steps.map(\.summary).joined().contains(value))
    }
    for command in bad {
        let add = ManagePlanner.addHook(event: "Stop", matcher: "", command: command, agent: .codex, roots: h.roots)
        #expect(says(add, "plain text"), "\(command)")
        #expect(add.steps.allSatisfy { $0.summary.contains("(hidden: may hold a secret)") }, "\(command)")
    }
}

// 3

@Test func replacingAnAgentListsWhatTheTargetLoses() throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".claude/agents/r.md", "---\nname: r\ndescription: \"d\"\n---\n\nNew.\n")
    try h.write(".omp/agent/agents/r.md", "---\nname: r\ndescription: d\nmodel: m\ntools: Read\npermissionMode: plan\n---\n\nOld.\n")
    try h.write(".codex/agents/r.toml", "name = \"r\"\nmodel = \"m\"\nsandbox_mode = \"read-only\"\ndeveloper_instructions = \"Old.\"\n")
    let omp = ManagePlanner.copyAgent(h.path + "/.claude/agents/r.md", from: .claude, to: .omp, roots: h.roots, replace: true)
    #expect(omp.gaps.first?.contains("permissionMode, tools, model") == true, "\(omp.gaps)")
    #expect(says(omp, "the replaced agent limited its tools; the copy does not"))
    let codex = ManagePlanner.copyAgent(h.path + "/.claude/agents/r.md", from: .claude, to: .codex, roots: h.roots, replace: true)
    #expect(codex.gaps.first?.contains("sandbox_mode, model") == true, "\(codex.gaps)")
}

// 4

@Test(arguments: [AgentID.claude, .codex])
func removeRereadsTheServerAndKeepsABackup(_ agent: AgentID) async throws {
    let h = try Home()
    defer { h.remove() }
    try h.fake(agent.rawValue)
    let rel = agent == .claude ? ".claude.json" : ".codex/config.toml"
    func file(_ value: String) -> String {
        agent == .claude ? "{\"mcpServers\": {\"p\": {\"command\": \"x\", \"env\": {\"K\": \"\(value)\"}}}}"
            : "[mcp_servers.p]\ncommand = \"x\"\n[mcp_servers.p.env]\nK = \"\(value)\"\n"
    }
    try h.write(rel, file("one"))
    let plan = ManagePlanner.removeMCP("p", agent: agent, roots: h.roots)
    try h.write(rel, file("two"))
    let refused = await h.applier().apply(plan)
    #expect(refused.failure?.contains("changed since the preview") == true)
    #expect(h.read("calls").isEmpty)

    let again = ManagePlanner.removeMCP("p", agent: agent, roots: h.roots)
    #expect(await h.applier().apply(again).failure == nil)
    #expect(h.read("calls").hasPrefix("mcp remove"))
    #expect(h.backups == [file("two")])

    try h.write(rel, agent == .claude ? #"{"mcpServers": {"p": {"command": "x"}}}"# : "[mcp_servers.p]\ncommand = \"x\"\n")
    let edit = ManagePlanner.editMCP("p", target: "y", agent: agent, roots: h.roots)
    try h.write(rel, agent == .claude ? #"{"mcpServers": {"p": {"command": "z"}}}"# : "[mcp_servers.p]\ncommand = \"z\"\n")
    try h.write("calls", "")
    #expect(await h.applier().apply(edit).failure?.contains("changed since the preview") == true)
    #expect(h.read("calls").isEmpty)
}

@Test func rollingCopyHoldsTheVersionBeforeTheLatestChange() async throws {
    let h = try Home()
    defer { h.remove() }
    try h.fake("claude")
    func file(_ names: [String]) -> String {
        "{\"mcpServers\": {" + names.map { "\"\($0)\": {\"command\": \"x\"}" }.joined(separator: ", ") + "}}"
    }
    let applier = h.applier()
    func remove(_ name: String, from names: [String]) async throws {
        try h.write(".claude.json", file(names))
        let plan = ManagePlanner.removeMCP(name, agent: .claude, roots: h.roots)
        #expect(await applier.apply(plan).failure == nil)
    }
    /// The first original (`""`) or the rolling copy (`".previous"`).
    func saved(_ suffix: String) throws -> String {
        let dir = applier.backupDirectory
        let names = try FileManager.default.contentsOfDirectory(atPath: dir).sorted()
        try #require(names.count == 2 && names[1] == names[0] + ".previous", "\(names)")
        let path = dir + "/" + names[0] + suffix
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
        return try String(contentsOfFile: path, encoding: .utf8)
    }
    try await remove("p", from: ["p"])
    // A server added after the first backup, then removed through Bratty.
    try await remove("later", from: ["p", "later"])
    #expect(try saved("") == file(["p"]))
    #expect(try saved(".previous") == file(["p", "later"]))
    try await remove("q", from: ["q"])
    #expect(try saved("") == file(["p"]))
    #expect(try saved(".previous") == file(["q"]))
}

// 5 and 10

@Test func addingAServerSaysItStartsByItselfAndIsVetted() throws {
    let h = try Home()
    defer { h.remove() }
    for agent in AgentID.allCases {
        let add = ManagePlanner.addMCP("s", target: "srv", agent: agent, roots: h.roots)
        #expect(!add.steps.isEmpty && says(add, "by itself at its next start"), "\(agent): \(add.gaps)")
        let secret = ManagePlanner.addMCP("s", target: "srv --token \(short)", agent: agent, roots: h.roots)
        // Written by a file edit after a warning, masked in the preview, never on a command line.
        #expect(says(secret, "plain text"), "\(agent): \(secret.gaps)")
        #expect(secret.steps.allSatisfy { if case .edit = $0.kind { !$0.summary.contains(short) } else { false } })
    }
    try h.write(".claude.json", #"{"mcpServers": {"c": {"command": "srv"}}}"#)
    let copy = SyncPlanner.plan(source: .claude, targets: [.codex, .omp], choices: [.mcp("c")], roots: h.roots)
    #expect(copy.gaps.filter { $0.contains("by itself at its next start") }.count == 2, "\(copy.gaps)")
}

@Test func disabledOnlyDifferenceOffersNoReplaceAndDashValuesAreRefused() throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".claude.json", #"{"mcpServers": {"s": {"command": "srv"}}}"#)
    try h.write(".omp/agent/mcp.json", #"{"mcpServers": {"s": {"command": "srv", "enabled": false}}}"#)
    let row = AgentOverview.read(roots: h.roots).rows.first { $0.name == "s" }
    #expect(row?.cells[.omp] == .differs && row?.replacements == [])
    for value in ["-x", "-1"] {
        #expect(ManagePlanner.setting("theme", value: value, agent: .omp, roots: h.roots).steps.isEmpty)
    }
}

// 7

@Test func copiesIntoLinkedFoldersNeedTheExtraConfirmation() async throws {
    let h = try Home()
    defer { h.remove() }
    try h.write("src/k/SKILL.md", "v")
    try h.link(".claude/skills", "elsewhere/skills")
    let skill = ManagePlanner.addSkill(from: h.path + "/src/k", agent: .claude, roots: h.roots)
    #expect(skill.steps.first?.outsideRoot == true)
    #expect(skill.steps.first?.realPath?.hasSuffix("/elsewhere/skills/k") == true)
    #expect(await h.applier().apply(skill).failure != nil)
    #expect(await h.applier().apply(skill, allowOutside: true).failure == nil)

    try h.write(".codex/agents/r.toml", "name = \"r\"\ndeveloper_instructions = \"New.\"\n")
    try h.link(".omp/agent/agents", "elsewhere/agents")
    try h.write("elsewhere/agents/r.md", "Old.\n")
    let agent = ManagePlanner.copyAgent(h.path + "/.codex/agents/r.toml", from: .codex, to: .omp, roots: h.roots, replace: true)
    #expect(agent.steps.last?.outsideRoot == true)
    let plain = ManagePlanner.addSkill(from: h.path + "/src/k", agent: .codex, roots: h.roots)
    #expect(plain.steps.first?.outsideRoot == false)
}

// 8

@Test(arguments: [false, true]) func failedReplacePutsTheOldCopyBack(_ lost: Bool) async throws {
    let h = try Home()
    defer { h.remove() }
    try h.write("src/k/SKILL.md", "new")
    try h.write(".claude/skills/k/SKILL.md", "old")
    let plan = ManagePlanner.addSkill(from: h.path + "/src/k", agent: .claude, roots: h.roots)
    try FileManager.default.removeItem(atPath: h.path + "/src/k")
    try h.link("src/k/out", "elsewhere")
    let outcome = await h.applier(lost: lost).apply(plan)
    let failure = outcome.failure ?? ""
    if lost {
        #expect(failure.contains("is in the Trash"), "\(failure)")
    } else {
        #expect(h.read(".claude/skills/k/SKILL.md") == "old")
        #expect(failure.contains("was put back"), "\(failure)")
        #expect(outcome.done.isEmpty)
    }
}

// 9

@Test func agentNamesAreQuotedAndLineBreaksRefused() throws {
    let text = ManagePlanner.render(.init(name: "null", description: "a: b", prompt: "p"), .claude)
    #expect(text.hasPrefix("---\nname: \"null\"\ndescription: \"a: b\"\n---\n"))
    let h = try Home()
    defer { h.remove() }
    try h.write(".codex/agents/r.toml", "name = \"a\\ntools: all\"\ndeveloper_instructions = \"p\"\n")
    let plan = ManagePlanner.copyAgent(h.path + "/.codex/agents/r.toml", from: .codex, to: .claude, roots: h.roots)
    #expect(plan.steps.isEmpty && says(plan, "line break"))
}

// 11

@Test func ompMarketplaceCommands() throws {
    let h = try Home()
    defer { h.remove() }
    func argv(_ a: MarketplaceAction, _ value: String = "") -> [[String]] {
        commands(ManagePlanner.marketplace(a, value, agent: .omp, roots: h.roots))
    }
    #expect(ManagePlanner.marketplaceList(.omp) == ["omp", "plugin", "marketplace", "list"])
    #expect(argv(.add, "owner/repo") == [["omp", "plugin", "marketplace", "add", "owner/repo"]])
    #expect(argv(.remove, "m") == [["omp", "plugin", "marketplace", "remove", "m"]])
    #expect(argv(.refresh) == [["omp", "plugin", "marketplace", "update"]])
    #expect(ManagePlanner.marketplaceList(.pi) == nil)
}

// 12

@Test func aSkillSharedByTwoAgentsIsRemovedOnce() async throws {
    let h = try Home()
    defer { h.remove() }
    try h.write(".agents/skills/s/SKILL.md", "---\nname: s\n---\n")
    let items = [AgentID.codex, .pi].flatMap { AgentScanner.scan($0, roots: h.roots).items(.skill) }
    #expect(items.count == 2)
    for change in [AgentChange.disable, .remove] {
        let plan = ManagePlanner.change(change, items: items, roots: h.roots, environment: [:])
        #expect(plan.steps.filter { if case .move = $0.kind { true } else if case .trash = $0.kind { true } else { false } }.count == 1)
    }
}
