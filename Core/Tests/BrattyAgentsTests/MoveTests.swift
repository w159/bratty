import CryptoKit
import Foundation
import Testing
@testable import BrattyAgents

private var fm: FileManager { .default }

/// Someone else's checkout with agent homes linking into it.
private struct Old {
    let home: String
    let old: String
    let new: String
    let roots: AgentRoots
    let applier: SyncApplier

    init() throws {
        home = resolve(NSTemporaryDirectory()) + "/bratty-move-" + UUID().uuidString
        old = home + "/checkout"
        new = home + "/.config/bratty/library"
        roots = AgentRoots(environment: ["HOME": home])
        let bin = home + "/trash"
        applier = SyncApplier(environment: ["HOME": home]) { url in
            try fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
            let to = URL(fileURLWithPath: bin + "/" + UUID().uuidString)
            try fm.moveItem(at: url, to: to)
            return to
        }
        try write("checkout/osprey.json", "{\"targets\": {\"claude\": {\"enabled\": true}, \"codex\": {\"enabled\": true}}}\n")
        try write("checkout/registry/active.json",
                  "{\"agents\": [], \"skills\": [{\"id\": \"s\", \"source\": \"skills/s\"}], \"commands\": [], \"hooks\": []}\n")
        try write("checkout/.osprey/state.json",
                  "{\"deployments\": [{\"target\": \"claude\", \"cls\": \"skills\", \"id\": \"s\", \"path\": \"\(home)/.claude/skills/s\", \"mode\": \"symlink\"}]}\n")
        try write("checkout/.git/HEAD", "ref")
        try write("checkout/assets/skills/s/SKILL.md", "skill s")
        try write("checkout/assets/plugins/p.txt", "plugin")
        try write("checkout/assets/scripts/run.sh", "run")
        try write("checkout/assets/mcp/mcp.json", "{\"mcpServers\": {}}\n")
        try write("elsewhere/far/SKILL.md", "far")
        try link("checkout/assets/skills/far", home + "/elsewhere/far")
        try link("checkout/assets/plugins/abs", old + "/assets/scripts/run.sh")
        try link(".claude/plugins", old + "/assets/plugins")
        try link(".claude/skills/s", old + "/assets/skills/s")
        try link(".claude/skills/far", old + "/assets/skills/far")
        try link(".claude/skills/rel", "../../checkout/assets/skills/s")
        try link(".claude/context-mode.ctx-v1-old", old + "/assets/scripts")
        try link(".claude/skills/broken", old + "/assets/skills/gone")
        try link(".claude/outside", old + "/registry")
        try link(".claude/backups/b/links/.claude/skills/s", old + "/assets/skills/s")
        try link(".pi/agent/skills", old + "/assets/skills")
        try write(".codex/config.toml", "# \(old)/assets/ note\n[[skills.config]]\npath = \"\(old)/assets/skills/s\"\n")
        try write(".pi/agent/mcp.json", "{\"mcpServers\": {\"a\": {\"command\": \"\(old)/assets/scripts/run.sh\"}}}\n")
        try write(".claude.json", "{\"projects\": {\"\(old)/assets/\": {}}, \"mcpServers\": {\"b\": {\"command\": \"\(old)/assets/scripts/run.sh\"}}}\n")
    }

    func write(_ path: String, _ text: String) throws {
        let full = home + "/" + path
        try fm.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: full, atomically: true, encoding: .utf8)
    }

    func link(_ path: String, _ to: String) throws {
        let full = home + "/" + path
        try fm.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: full, withDestinationPath: to)
    }

    func read(_ path: String) -> String { (try? String(contentsOfFile: home + "/" + path, encoding: .utf8)) ?? "" }
    func to(_ path: String) -> String { (try? fm.destinationOfSymbolicLink(atPath: home + "/" + path)) ?? "" }

    /// Every entry below `dir` with its link text or content.
    func snapshot(_ dir: String = "") -> [String: String] {
        let top = dir.isEmpty ? home : home + "/" + dir
        var out: [String: String] = [:]
        for case let rel as String in fm.enumerator(atPath: top) ?? .init() {
            let p = top + "/" + rel
            if rel.hasPrefix("Library/") || rel == "Library" { continue } // Bratty's own backups
            if let link = try? fm.destinationOfSymbolicLink(atPath: p) { out[rel] = "-> " + link }
            else if let d = fm.contents(atPath: p) { out[rel] = SHA256.hash(data: d).description }
            else { out[rel] = "dir" }
        }
        return out
    }
}

private let skillS = LibraryID(kind: .skill, name: "s")

@Test func locateNeverAdoptsAFoundFolder() throws {
    let w = try Old()
    #expect(AgentLibrary.locate(roots: w.roots) == nil)
    #expect(AgentLibrary.found(roots: w.roots)?.root == w.old)
}

@Test func removingALinkedItemWithoutALibraryKeepsTheFoundFolder() async throws {
    let w = try Old()
    let before = w.snapshot("checkout")
    // Through a folder link the "item" is the source itself.
    let out = await w.applier.apply(SyncPlanner.removal(of: ["s"], from: .pi, roots: w.roots))
    #expect(out.failure != nil)
    #expect(w.snapshot("checkout") == before)
    #expect(await w.applier.apply(SyncPlanner.removal(of: ["s"], from: .claude, roots: w.roots)).failure == nil)
    #expect(!exists(w.home + "/.claude/skills/s") && w.snapshot("checkout") == before)
}

@Test func moveCopiesRelinksAndLeavesTheOldFolder() async throws {
    let w = try Old()
    let before = w.snapshot("checkout")
    let stale = AgentLibrary(root: w.old).sync(roots: w.roots)
    let plan = AgentLibrary.move(from: w.old, to: w.new, roots: w.roots)
    let out = await w.applier.apply(plan)
    #expect(out.failure == nil)
    #expect(w.snapshot("checkout") == before)
    #expect(w.to(".claude/plugins") == w.new + "/assets/plugins")
    #expect(w.to(".claude/skills/s") == w.new + "/assets/skills/s")
    #expect(w.to(".claude/skills/rel") == w.new + "/assets/skills/s")
    #expect(w.to(".claude/backups/b/links/.claude/skills/s") == w.new + "/assets/skills/s")
    #expect(w.to(".claude/skills/far") == w.new + "/assets/skills/far")
    #expect(w.to(".claude/context-mode.ctx-v1-old") == w.new + "/assets/scripts")
    #expect(w.to(".pi/agent/skills") == w.new + "/assets/skills")
    #expect(w.to(".config/bratty/library/assets/plugins/abs") == w.new + "/assets/scripts/run.sh")
    #expect(w.to(".config/bratty/library/assets/skills/far") == w.home + "/elsewhere/far")
    #expect(w.to(".claude/skills/broken") == w.old + "/assets/skills/gone")
    #expect(w.to(".claude/outside") == w.old + "/registry")
    #expect(plan.gaps.contains { $0.contains("skills/broken") })
    #expect(plan.gaps.contains { $0.contains(".claude/outside") })
    #expect(exists(w.new + "/library.json") && !exists(w.new + "/osprey.json") && !exists(w.new + "/.git"))
    #expect(w.read(".config/bratty/library/.state/deployments.json").contains(".claude/skills/s"))
    #expect(w.read(".codex/config.toml") == "# \(w.old)/assets/ note\n[[skills.config]]\npath = \"\(w.new)/assets/skills/s\"\n")
    #expect(w.read(".pi/agent/mcp.json").contains(w.new + "/assets/scripts/run.sh"))
    #expect(w.read(".claude.json").contains("\"projects\": {\"\(w.old)/assets/\": {}}"))
    #expect(w.read(".claude.json").contains("\"command\": \"\(w.new)/assets/scripts/run.sh\""))

    try fm.moveItem(atPath: w.old, toPath: w.home + "/gone")
    let library = try #require(AgentLibrary.locate(roots: w.roots))
    #expect(library.root == w.new)
    for p in [".claude/plugins", ".claude/skills/s", ".claude/skills/rel", ".pi/agent/skills"] {
        #expect(fm.fileExists(atPath: w.home + "/" + p))
    }
    #expect(library.items(roots: w.roots).contains { $0.id == skillS && $0.states[.claude] == .on })
    let now = library.sync(roots: w.roots)
    #expect(now.gaps.count <= stale.gaps.count && now.steps.count <= stale.steps.count)
    try fm.moveItem(atPath: w.home + "/gone", toPath: w.old)
    for on in [false, true] {
        let change = library.setActive([skillS], on: on, targets: [.claude], roots: w.roots)
        #expect(await w.applier.apply(change).failure == nil)
    }
    #expect(w.snapshot("checkout") == before)
}

@Test func moveRollsEverythingBack() async throws {
    let w = try Old()
    let before = w.snapshot()
    var plan = AgentLibrary.move(from: w.old, to: w.new, roots: w.roots)
    var bad = SyncStep(id: plan.steps.count, target: .claude, kind: .forget(path: w.home + "/no/such"))
    bad.rollback = true
    plan.steps.append(bad)
    let out = await w.applier.apply(plan)
    #expect(out.failure != nil)
    var after = w.snapshot()
    after[".config"] = before[".config"]
    after[".config/bratty"] = before[".config/bratty"]
    #expect(after == before)
}

@Test func rollbackKeepsTheCopyWhileALinkStillNeedsIt() async throws {
    let w = try Old()
    let locked = w.home + "/.pi/agent"
    defer { chmod(locked, 0o755) }
    var plan = AgentLibrary.move(from: w.old, to: w.new, roots: w.roots)
    plan.steps.append(SyncStep(id: plan.steps.count, target: .claude, kind: .trash(path: w.home + "/elsewhere/far")))
    // The last step locks a folder and fails, so one link cannot go back.
    let applier = SyncApplier(environment: ["HOME": w.home]) { _ in
        chmod(locked, 0o500)
        throw SyncError(message: "stop")
    }
    let out = await applier.apply(plan)
    #expect(w.to(".claude/plugins") == w.old + "/assets/plugins")
    #expect(w.to(".pi/agent/skills") == w.new + "/assets/skills" && exists(w.new + "/assets/skills/s/SKILL.md"))
    #expect(out.failure?.contains("was kept") == true)
}

@Test func moveRefusals() throws {
    let w = try Old()
    for new in [w.old + "/inside", w.home, w.home + "/.claude"] {
        let plan = AgentLibrary.move(from: w.old, to: new, roots: w.roots)
        #expect(plan.steps.isEmpty && !plan.gaps.isEmpty)
    }
    #expect(AgentLibrary.move(from: w.home + "/elsewhere", to: w.new, roots: w.roots).steps.isEmpty)
}
