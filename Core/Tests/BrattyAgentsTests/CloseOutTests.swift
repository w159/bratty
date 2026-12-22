import Foundation
import Testing
@testable import BrattyAgents

private var fm: FileManager { .default }

private struct Home {
    let path: String
    let env: [String: String]
    var roots: AgentRoots { AgentRoots(environment: env) }
    // Not "library": on a case-blind disk that is the home's own Library folder.
    var root: String { path + "/repo" }
    var library: AgentLibrary { AgentLibrary(root: root) }

    init(state: Bool = false) {
        path = resolve(NSTemporaryDirectory()) + "/bratty-close-" + UUID().uuidString
        var e = ["HOME": path, "PATH": path + "/bin"]
        if state { e["BRATTY_STATE_DIR"] = path + "/state" }
        env = e
    }

    func remove() { try? fm.removeItem(atPath: path) }

    func write(_ rel: String, _ text: String) throws {
        let file = path + "/" + rel
        try fm.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: file, atomically: false, encoding: .utf8)
    }
    func read(_ rel: String) -> String { (try? String(contentsOfFile: path + "/" + rel, encoding: .utf8)) ?? "" }
    func has(_ rel: String) -> Bool { exists(path + "/" + rel) }
    func link(_ rel: String, to: String) throws {
        let file = path + "/" + rel
        try fm.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: file, withDestinationPath: path + "/" + to)
    }
    func items(_ agent: AgentID, _ kind: ItemKind) -> [AgentItem] { AgentScanner.scan(agent, roots: roots).items(kind) }

    var applier: SyncApplier {
        let bin = path + "/trash"
        return SyncApplier(environment: env) {
            try fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
            let to = URL(fileURLWithPath: bin + "/" + UUID().uuidString)
            try fm.moveItem(at: $0, to: to)
            return to
        }
    }

    func apply(_ plan: SyncPlan) async {
        let out = await applier.apply(plan, allowOutside: true)
        #expect(out.failure == nil, "\(out.failure ?? "")")
    }

    func change(_ c: AgentChange, _ items: [AgentItem]) -> SyncPlan {
        ManagePlanner.change(c, items: items, roots: roots, environment: env)
    }

    /// A library with these skills listed, and these others only lying in its folder.
    func makeLibrary(skills: [String], unlisted: [String] = [], mcp: String = "{}",
                     targets: String = #""claude": {"enabled": true}, "codex": {"enabled": true}"#) throws {
        try write("repo/osprey.json", "{\"targets\": {\(targets)}}\n")
        let entries = skills.map { #"{"id": "\#($0)", "source": "skills/\#($0)"}"# }.joined(separator: ", ")
        try write("repo/registry/active.json", "{\"agents\": [], \"skills\": [\(entries)]}\n")
        for s in skills + unlisted { try write("repo/assets/skills/\(s)/SKILL.md", s) }
        try write("repo/assets/mcp/mcp.json", "{\"mcpServers\": \(mcp)}\n")
    }
}

private func skill(_ name: String) -> LibraryID { LibraryID(kind: .skill, name: name) }

/// Runs only with BRATTY_OSPREY naming a script that prints osprey's dry-run plan for (library, home).
@Test(.enabled(if: ProcessInfo.processInfo.environment["BRATTY_OSPREY"] != nil))
func ospreyPlansNothingForWhatBrattyApplied() async throws {
    let h = Home()
    defer { h.remove() }
    try h.makeLibrary(skills: ["a", "b"], mcp: #"{"s": {"command": "srv"}, "u": {"url": "https://example.invalid/mcp"}}"#,
                      targets: #""claude": {"enabled": true}, "codex": {"enabled": true}"#)
    try h.write("repo/assets/agents/r.md", "---\ndescription: does r\n---\nbody\n")
    try h.write("repo/registry/active.json", #"{"agents": [{"id": "r", "source": "agents/r.md"}], "skills": [{"id": "a", "source": "skills/a"}, {"id": "b", "source": "skills/b"}], "commands": [], "hooks": []}"#)
    await h.apply(h.library.sync(roots: h.roots))
    let ids = [skill("a"), LibraryID(kind: .agent, name: "r"), LibraryID(kind: .mcp, name: "s")]
    await h.apply(h.library.setActive(ids, on: false, targets: [.codex], roots: h.roots))
    await h.apply(h.library.setActive([skill("a")], on: false, targets: [.claude], roots: h.roots))
    await h.apply(h.library.setActive([skill("a")], on: true, targets: [.codex], roots: h.roots))
    let script = ProcessInfo.processInfo.environment["BRATTY_OSPREY"]!
    let node = Process(), pipe = Pipe()
    node.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    node.arguments = ["node", "--experimental-strip-types", "--no-warnings", script, h.root, h.path]
    node.environment = ["HOME": h.path, "PATH": ProcessInfo.processInfo.environment["PATH"] ?? ""]
    node.standardOutput = pipe
    node.standardError = pipe
    try node.run()
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    node.waitUntilExit()
    print(out)
    #expect(node.terminationStatus == 0, "\(out)")
}

// 1
@Test func splittingAFolderLinkKeepsEverythingButTheOneTurnedOff() async throws {
    let h = Home()
    defer { h.remove() }
    try h.makeLibrary(skills: ["a", "b"], unlisted: ["loose"])
    try h.write("repo/assets/skills/notes.txt", "n")
    try h.link(".claude/skills", to: "repo/assets/skills")
    await h.apply(h.library.setActive([skill("a")], on: false, targets: [.claude], roots: h.roots))
    #expect(!isLink(h.path + "/.claude/skills"))
    #expect(try fm.contentsOfDirectory(atPath: h.path + "/.claude/skills").sorted() == ["b", "loose", "notes.txt"])
    #expect(h.has("repo/assets/skills/a/SKILL.md"))
    // A later full sync leaves what the list never named.
    await h.apply(h.library.sync(targets: [.claude], roots: h.roots))
    #expect(h.has(".claude/skills/loose/SKILL.md"))
}

// 2
@Test func skillsOfTwoAgentsAndPlainHooksGoInOnePlan() async throws {
    let h = Home()
    defer { h.remove() }
    try h.makeLibrary(skills: ["a", "b", "c", "d"])
    await h.apply(h.library.sync(roots: h.roots))
    try AgentLibrary.choose(h.root, roots: h.roots)
    try h.write(".claude/settings.json",
                #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "one"}, {"type": "command", "command": "two"}]}]}}"#)
    for codexNames in [["a", "b", "c"], ["b", "c"]] {
        let picked = h.items(.claude, .skill).filter { ["a", "b", "c"].contains($0.name) }
            + h.items(.codex, .skill).filter { codexNames.contains($0.name) }
        let hooks = h.items(.claude, .hook)
        let plan = h.change(.disable, picked + hooks)
        #expect(!plan.gaps.contains { $0.contains("preview this again") }, "\(plan.gaps)")
        let edited = plan.steps.compactMap { if case let .edit(p, _, _, _) = $0.kind { p } else { nil } }
        #expect(Set(edited).count == edited.count, "\(edited)")
        await h.apply(plan)
        for name in ["a", "b", "c"] {
            #expect(!h.has(".claude/skills/\(name)"))
            #expect(h.has(".codex/skills/\(name)") == !codexNames.contains(name))
        }
        #expect(!h.read(".claude/settings.json").contains("\"one\""))
        #expect(!h.read(".claude/settings.json").contains("\"two\""))
        #expect(h.library.sync(roots: h.roots).steps.isEmpty)
        let again = h.items(.claude, .skill).filter { ["a", "b", "c"].contains($0.name) && $0.enabled == true }
        #expect(again.isEmpty && h.change(.disable, picked.filter { $0.agent == .claude && again.contains($0) }).steps.isEmpty)
        // Back to the start for the second selection.
        await h.apply(h.library.setActive(["a", "b", "c"].map(skill), on: true, targets: [.claude, .codex], roots: h.roots))
        await h.apply(h.change(.enable, h.items(.claude, .hook).filter { $0.enabled == false }))
    }
}

// 3
@Test func codexServersWithoutATableOfTheirOwnAreEdited() throws {
    let inline = "[mcp_servers]\ns = { command = \"x\", args = [\"a]\"] }\nt = { url = \"https://example.invalid\" }\n"
    let off = try ShelfTOML.set([("enabled", "false")], table: ["mcp_servers", "s"], in: inline)
    #expect(off.contains("enabled = false") && off.contains("args = [\"a]\"]"), "\(off)")
    let swapped = try ShelfTOML.set([("command", "\"y\""), ("args", nil), ("url", nil)], table: ["mcp_servers", "s"], in: off)
    #expect(swapped.contains("command = \"y\"") && !swapped.contains("args"), "\(swapped)")
    #expect(try ShelfTOML.removeTable(["mcp_servers", "s"], in: inline) == "[mcp_servers]\nt = { url = \"https://example.invalid\" }\n")
    let dotted = "model = \"m\"\nmcp_servers.d.command = \"x\"\n"
    let changed = try ShelfTOML.set([("command", "\"z\""), ("enabled", "false")], table: ["mcp_servers", "d"], in: dotted)
    #expect(changed == "model = \"m\"\nmcp_servers.d.command = \"z\"\nmcp_servers.d.enabled = false\n")
}

@Test func addingAServerEditsTheFileAndASecretPluginNameIsStillRefused() async throws {
    let h = Home()
    defer { h.remove() }
    try h.write(".codex/config.toml", "model = \"m\"\n")
    for agent in [AgentID.claude, .codex] {
        let plan = ManagePlanner.addMCP("s.x", target: "srv --flag", agent: agent, roots: h.roots)
        #expect(plan.steps.allSatisfy { if case .edit = $0.kind { true } else { false } } && !plan.steps.isEmpty)
        await h.apply(plan)
        #expect(try SyncPlanner.read(agent, h.roots)["s.x"]?.command == ["srv", "--flag"])
    }
    let plugin = ManagePlanner.plugin(.install, "x@ghp_abcdefgh12345678", agent: .claude, roots: h.roots, environment: h.env)
    #expect(plugin.steps.isEmpty && !plugin.gaps.joined().contains("terminal"))
}

// 4
@Test func aLibraryServerForClaudeIsInTheFileClaudeReads() async throws {
    let h = Home()
    defer { h.remove() }
    try h.makeLibrary(skills: [], mcp: #"{"s": {"command": "srv"}}"#)
    try h.write(".claude.json", #"{"numStartups": 3, "mcpServers": {"mine": {"command": "m"}}}"#)
    let s = LibraryID(kind: .mcp, name: "s")
    await h.apply(h.library.sync(targets: [.claude], roots: h.roots))
    #expect(h.read(".claude.json").contains("\"srv\"") && h.read(".claude/mcp/mcp.json").contains("\"srv\""))
    #expect(h.read(".claude.json").contains("\"numStartups\": 3"))
    #expect(h.library.items(roots: h.roots).first { $0.id == s }?.states[.claude] == .on)
    await h.apply(h.library.setActive([s], on: false, targets: [.claude], roots: h.roots))
    #expect(!h.read(".claude.json").contains("\"srv\"") && h.read(".claude.json").contains("\"mine\""))
    await h.apply(h.library.setActive([s], on: true, targets: [.claude], roots: h.roots))
    try h.write(".claude.json", h.read(".claude.json").replacingOccurrences(of: "\"srv\"", with: "\"edited\""))
    await h.apply(h.library.setActive([s], on: false, targets: [.claude], roots: h.roots))
    #expect(h.read(".claude.json").contains("\"edited\""))
}

// 5
@Test func theLibraryChoiceSitsNextToTheShelf() throws {
    let h = Home(state: true)
    defer { h.remove() }
    try h.makeLibrary(skills: [])
    try AgentLibrary.choose(h.root, roots: h.roots)
    #expect(h.read("state/library") == h.root)
    #expect(AgentLibrary.locate(roots: h.roots)?.root == h.root)
}

// 6
@Test func anAddThatFailsLeavesNoCopyInTheLibrary() async throws {
    let h = Home()
    defer { h.remove() }
    try h.makeLibrary(skills: [])
    try h.write(".claude/skills/new/SKILL.md", "n")
    try h.write(".claude/agents/r.md", "r")
    let registry = h.root + "/registry"
    let skillPlan = h.library.add(from: h.path + "/.claude/skills/new", kind: .skill, targets: [.claude], roots: h.roots)
    let agentPlan = h.library.add(from: h.path + "/.claude/agents/r.md", kind: .agent, targets: [.claude], roots: h.roots)
    try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: registry)
    defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: registry) }
    for plan in [skillPlan, agentPlan] { #expect(await h.applier.apply(plan).failure != nil) }
    #expect(!h.has("repo/assets/skills/new") && !h.has("repo/assets/agents/r.md"))
    #expect(h.read(".claude/skills/new/SKILL.md") == "n" && h.read(".claude/agents/r.md") == "r")
}

// 8
@Test func pluginsGoOffAndOnForEveryAgent() async throws {
    let h = Home()
    defer { h.remove() }
    try h.write(".claude/settings.json", #"{"enabledPlugins": {"p@m": true}}"#)
    try h.write(".codex/config.toml", "[plugins.\"p@m\"]\nenabled = true\n")
    try h.write(".omp/plugins/omp-plugins.lock.json", #"{"plugins": {"p": {"enabled": true}}}"#)
    try h.write(".pi/agent/settings.json", #"{"packages": ["npm:p", "npm:q"]}"#)
    for agent in AgentID.allCases {
        let on = h.items(agent, .plugin).filter { $0.name != "npm:q" }
        #expect(on.count == 1, "\(agent): \(on.map(\.name))")
        await h.apply(h.change(.disable, on))
        let off = h.items(agent, .plugin).filter { $0.name != "npm:q" }
        #expect(off.map(\.enabled) == [false], "\(agent)")
        await h.apply(h.change(.enable, off))
        #expect(h.items(agent, .plugin).filter { $0.name != "npm:q" }.map(\.enabled) == [true], "\(agent)")
    }
}

@Test func theShelfIsPrivateAndAnItemThatIsOffCanBeRemoved() async throws {
    let h = Home()
    defer { h.remove() }
    try h.write(".claude/skills/own/SKILL.md", "o")
    await h.apply(h.change(.disable, h.items(.claude, .skill)))
    let shelf = h.roots.shelf
    var records = 0
    for rel in fm.enumerator(atPath: shelf)?.compactMap({ $0 as? String }) ?? [] {
        let a = try fm.attributesOfItem(atPath: shelf + "/" + rel)
        let mode = a[.posixPermissions] as? Int
        if rel.hasSuffix(".json") { records += 1; #expect(mode == 0o600, "\(rel)") }
        else if a[.type] as? FileAttributeType == .typeDirectory && rel.split(separator: "/").count < 3 {
            #expect(mode == 0o700, "\(rel)")
        }
    }
    #expect(records == 1)
    await h.apply(h.change(.remove, h.items(.claude, .skill)))
    #expect(h.items(.claude, .skill).isEmpty && !h.has(".claude/skills/own"))
}

@Test func savingASharedFileSaysWhoSharesIt() async throws {
    let h = Home()
    defer { h.remove() }
    try h.makeLibrary(skills: ["a"])
    await h.apply(h.library.sync(roots: h.roots))
    try AgentLibrary.choose(h.root, roots: h.roots)
    let file = h.path + "/.claude/skills/a/SKILL.md"
    let plan = ManagePlanner.saveFile(file, old: "a", new: "a2", agent: .claude, roots: h.roots)
    #expect(plan.gaps.contains { $0.contains("shared by claude, codex") }, "\(plan.gaps)")
}

@Test func copyModeOpencodeAndVscodeAndDeletingAServer() async throws {
    let h = Home()
    defer { h.remove() }
    try h.makeLibrary(skills: ["a"], mcp: #"{"s": {"command": "srv", "args": ["1"]}}"#,
                      targets: #""claude": {"enabled": true, "mode": "copy"}, "opencode": {"enabled": true}, "vscode": {"enabled": true}"#)
    await h.apply(h.library.sync(roots: h.roots))
    #expect(!isLink(h.path + "/.claude/skills/a") && h.read(".claude/skills/a/SKILL.md") == "a")
    let open = h.read(".config/opencode/opencode.jsonc"), code = h.read("Library/Application Support/Code/User/mcp.json")
    #expect(open.contains("\"mcp\"") && open.contains("\"local\""), "\(open)")
    #expect(code.contains("\"servers\"") && code.contains("\"stdio\""), "[\(code)]")
    #expect(h.library.sync(roots: h.roots).steps.isEmpty)
    await h.apply(h.library.delete([LibraryID(kind: .mcp, name: "s")], roots: h.roots))
    for file in [".config/opencode/opencode.jsonc", "Library/Application Support/Code/User/mcp.json", ".claude.json",
                 ".claude/mcp/mcp.json", "repo/assets/mcp/mcp.json"] {
        #expect(!h.read(file).contains("srv"), "\(file)")
    }
}
