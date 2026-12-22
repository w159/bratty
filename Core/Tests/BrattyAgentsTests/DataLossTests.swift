import Foundation
import Testing
@testable import BrattyAgents

private var fm: FileManager { .default }

/// Made-up homes and a library below one temp folder, with an injected trash.
private struct Box {
    let home: String
    let env: [String: String]
    let roots: AgentRoots
    let applier: SyncApplier
    var library: AgentLibrary { AgentLibrary(root: home + "/lib") }

    init() throws {
        let h = resolve(NSTemporaryDirectory()) + "/bratty-loss-" + UUID().uuidString
        home = h
        env = ["HOME": h, "PATH": h + "/bin", "BRATTY_STATE_DIR": h + "/state"]
        roots = AgentRoots(environment: env)
        applier = SyncApplier(environment: env) {
            try FileManager.default.createDirectory(atPath: h + "/trash", withIntermediateDirectories: true)
            let to = URL(fileURLWithPath: h + "/trash/" + UUID().uuidString)
            try FileManager.default.moveItem(at: $0, to: to)
            return to
        }
        try fm.createDirectory(atPath: h + "/.claude", withIntermediateDirectories: true)
    }

    func put(_ rel: String, _ text: String) throws {
        try fm.createDirectory(atPath: ((home + rel) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: home + rel, atomically: false, encoding: .utf8)
    }
    func read(_ rel: String) -> String { (try? String(contentsOfFile: home + rel, encoding: .utf8)) ?? "<gone>" }
    func link(_ rel: String, _ to: String) throws {
        try fm.createDirectory(atPath: ((home + rel) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: home + rel, withDestinationPath: to)
    }
    var trashed: [String] { (try? fm.contentsOfDirectory(atPath: home + "/trash")) ?? [] }
    func remove() { try? fm.removeItem(atPath: home) }

    func library(_ agents: [String]) throws {
        try put("/lib/osprey.json", "{\"targets\":{\"claude\":{\"enabled\":true}}}")
        let entries = agents.map { "{\"id\": \"\($0)\", \"source\": \"agents/\($0).md\"}" }.joined(separator: ", ")
        try put("/lib/registry/active.json", "{\n  \"agents\": [\(entries)],\n  \"skills\": [],\n  \"commands\": [],\n  \"hooks\": []\n}\n")
        try fm.createDirectory(atPath: home + "/lib/assets/agents", withIntermediateDirectories: true)
        for a in agents { try put("/lib/assets/agents/\(a).md", "---\nname: \(a)\ndescription: d\n---\n") }
    }

    func items(_ kind: ItemKind) -> [AgentItem] { AgentScanner.scan(.claude, roots: roots).items(kind) }
    func change(_ change: AgentChange, _ items: [AgentItem]) -> SyncPlan {
        ManagePlanner.change(change, items: items, roots: roots, environment: env)
    }
}

// Defect 2: a real folder put where the link was must not be deleted.
@Test func disableRefusesAFolderPutWhereTheLinkWas() async throws {
    let b = try Box()
    defer { b.remove() }
    try b.put("/repo/s/SKILL.md", "---\nname: s\ndescription: d\n---\n")
    try b.link("/.claude/skills/s", b.home + "/repo/s")
    let plan = b.change(.disable, b.items(.skill))
    try fm.removeItem(atPath: b.home + "/.claude/skills/s")
    try b.put("/.claude/skills/s/work.sh", "only copy\n")
    let out = await b.applier.apply(plan, allowOutside: true)
    #expect(out.failure?.contains("changed since the preview") == true)
    #expect(b.read("/.claude/skills/s/work.sh") == "only copy\n")
    // Nothing is left behind: no shelf entry for a skill that was not taken out.
    #expect(!b.items(.skill).contains { $0.shelf != nil })
}

@Test func relativeLinkGoesOffAndOnAgain() async throws {
    let b = try Box()
    defer { b.remove() }
    try b.put("/repo/s/SKILL.md", "---\nname: s\ndescription: d\n---\n")
    try b.link("/.claude/skills/s", "../../repo/s")
    #expect(await b.applier.apply(b.change(.disable, b.items(.skill)), allowOutside: true).failure == nil)
    #expect(!exists(b.home + "/.claude/skills/s"))
    #expect(await b.applier.apply(b.change(.enable, b.items(.skill)), allowOutside: true).failure == nil)
    #expect(try fm.destinationOfSymbolicLink(atPath: b.home + "/.claude/skills/s") == "../../repo/s")
}

// Defect 6: an edit made after the preview must survive.
@Test func addStopsWhenTheSourceChanged() async throws {
    let b = try Box()
    defer { b.remove() }
    try b.library([])
    try b.put("/.claude/agents/a.md", "---\nname: a\ndescription: d\n---\nOLD\n")
    let registry = b.read("/lib/registry/active.json")
    let plan = b.library.add(from: b.home + "/.claude/agents/a.md", kind: .agent, targets: [.claude], roots: b.roots)
    try b.put("/.claude/agents/a.md", "NEWER\n")
    let out = await b.applier.apply(plan, allowOutside: true)
    #expect(out.failure?.contains("changed since the preview") == true)
    #expect(b.read("/.claude/agents/a.md") == "NEWER\n" && b.trashed.isEmpty)
    #expect(!exists(b.home + "/lib/assets/agents/a.md"))
    #expect(b.read("/lib/registry/active.json") == registry)
}

@Test func addSkillStopsWhenTheSourceChangedAfterTheCopy() async throws {
    let b = try Box()
    defer { b.remove() }
    try b.library([])
    try b.put("/.claude/skills/s/SKILL.md", "---\nname: s\ndescription: d\n---\n")
    try b.put("/.claude/skills/s/work.sh", "OLD\n")
    var plan = b.library.add(from: b.home + "/.claude/skills/s", kind: .skill, targets: [.claude], roots: b.roots)
    // Stands in for an outside edit between the copy and the trash.
    var edit = plan.steps[0]
    edit.kind = .edit(path: b.home + "/.claude/skills/s/work.sh", old: "OLD\n", new: "NEWER\n", added: "outside")
    edit.rollback = false
    edit.id = 99
    plan.steps.insert(edit, at: 1)
    let out = await b.applier.apply(plan, allowOutside: true)
    #expect(out.failure?.contains("changed since the preview") == true)
    #expect(b.read("/.claude/skills/s/work.sh") == "NEWER\n" && b.trashed.isEmpty)
    #expect(!exists(b.home + "/lib/assets/skills/s"))
}

// Defect 7: a failed settings edit must not leave a second copy on the shelf.
private let hook = "{\"type\": \"command\", \"command\": \"echo hi\"}"
private let settings = "{\n  \"hooks\": {\"Stop\": [{\"hooks\": [\(hook)]}]}\n}\n"
private func copies(_ text: String) -> Int { text.components(separatedBy: "echo hi").count - 1 }

@Test func failedHookEditLeavesNoRecord() async throws {
    let b = try Box()
    defer { b.remove() }
    try b.put("/.claude/settings.json", settings)
    let plan = b.change(.disable, b.items(.hook))
    try b.put("/.claude/settings.json", settings.replacingOccurrences(of: "{\n  \"hooks\"", with: "{\n  \"model\": \"z\",\n  \"hooks\""))
    let out = await b.applier.apply(plan)
    #expect(out.failure != nil)
    #expect(b.items(.hook).map { $0.shelf == nil } == [true])
    #expect(!out.done.contains { $0.contains("echo hi") })
}

@Test func restoreSkipsAHandlerThatIsThere() async throws {
    let b = try Box()
    defer { b.remove() }
    try b.put("/.claude/settings.json", settings)
    #expect(await b.applier.apply(b.change(.disable, b.items(.hook))).failure == nil)
    // Put back by hand, with something else changed so the exact-bytes path is not taken.
    try b.put("/.claude/settings.json", "{\n  \"model\": \"z\",\n  \"hooks\": {\"Stop\": [{\"hooks\": [\(hook)]}]}\n}\n")
    let shelved = b.items(.hook).filter { $0.shelf != nil }
    #expect(await b.applier.apply(b.change(.enable, shelved)).failure == nil)
    #expect(copies(b.read("/.claude/settings.json")) == 1)
    #expect(b.items(.hook).map { $0.shelf == nil } == [true])
}

@Test func aLaterFailureKeepsTheRecordOfACutThatHappened() async throws {
    let b = try Box()
    defer { b.remove() }
    try b.put("/.claude/settings.json", settings)
    try b.put("/.claude/skills/s/SKILL.md", "---\nname: s\ndescription: d\n---\n")
    let plan = b.change(.disable, b.items(.hook) + b.items(.skill))
    try fm.removeItem(atPath: b.home + "/.claude/skills/s")
    #expect(await b.applier.apply(plan).failure != nil)
    #expect(copies(b.read("/.claude/settings.json")) == 0)
    #expect(b.items(.hook).contains { $0.shelf != nil })
    #expect(!b.items(.skill).contains { $0.shelf != nil })
}

// Defect 11: a split folder link that fails part way goes back to the link.
@Test func failedSplitPutsTheFolderLinkBack() async throws {
    let b = try Box()
    defer { b.remove() }
    try b.library(["a", "b", "c"])
    try b.link("/.claude/agents", b.home + "/lib/assets/agents")
    let config = b.read("/lib/osprey.json")
    var plan = b.library.setActive([LibraryID(kind: .agent, name: "b")], on: false, targets: [.claude], roots: b.roots)
    let links = plan.steps.indices.filter { if case .link = plan.steps[$0].kind { true } else { false } }
    try #require(links.count == 2)
    try b.put("/blocker", "a file, so the second link cannot be made")
    plan.steps[links[1]].kind = .link(path: b.home + "/blocker/x", to: b.home + "/lib/assets/agents/c.md")
    let out = await b.applier.apply(plan, allowOutside: true)
    #expect(out.failure != nil)
    #expect((try? fm.destinationOfSymbolicLink(atPath: b.home + "/.claude/agents")) == b.home + "/lib/assets/agents")
    #expect(b.read("/lib/osprey.json") == config)
    #expect(exists(b.home + "/lib/assets/agents/a.md") && exists(b.home + "/lib/assets/agents/c.md"))
}

// Defect 9.
@Test(arguments: [
    "cli --token s3cretv", "cli --password s3cretv", "cli --password=s3cretv", "cli --client-secret s3cretv",
    "cli --api-key \"s3cretv two\"", "curl -u bob:s3cretv http://x", "curl --user 'bob:s3cretv two' http://x", // fake value, gitleaks:allow
    "sshpass -p s3cretv ssh h", "curl -H 'Cookie: sid=s3cretv; t=s3cretv' http://x", "Set-Cookie: sid=s3cretv; Path=/",
    "jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJzM2NyZXR2In0.s3cretvsig", "curl -H 'X-Auth: s3cretv' http://x", // fake value, gitleaks:allow
    "password = \"correct horse s3cretv battery\"", "api_key: 'two words s3cretv'",
])
func secretsAreMasked(_ text: String) {
    let shown = AgentSecrets.mask(text)
    #expect(!shown.contains("s3cretv") && !shown.contains("eyJzdWIi") && shown.contains("***"), "\(shown)")
    #expect(!shown.contains("horse") && !shown.contains("battery") && !shown.contains("two"), "\(shown)")
}

@Test(arguments: [
    "git commit -u", "git push -u origin main", "docker run -p 80:80 img", "docker run -u 1000:1000 img",
    "the token count is 5", "mkdir -p dir", "git commit --author \"Jo Doe\"", "ssh -p 22 host",
    "llm --max-tokens 4096", "docker login --password-stdin host", "cli --token-file /etc/x/token", "cli --auth-type oauth",
])
func ordinaryTextIsNotMasked(_ text: String) {
    #expect(AgentSecrets.mask(text) == text)
}

@Test(arguments: [String(repeating: "token", count: 819), String(repeating: "--secret-", count: 455),
                  String(repeating: "aGVsbG8gd29ybGQ", count: 273), String(repeating: "x-", count: 2048)])
func maskingALongLineIsFast(_ line: String) {
    #expect(ContinuousClock().measure { _ = AgentSecrets.mask(line) } < .seconds(2))
}

@Test func displayMasksAUserAndPasswordGivenAsTwoWords() {
    #expect(!AgentCommand.display(["curl", "-u", "bob:s3cretv"]).contains("s3cretv"))
}
