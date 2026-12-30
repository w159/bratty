import Foundation
import Testing
@testable import BrattyHooks

@Suite struct SkillInstallTests {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    func home() throws -> (URL, [String: String]) {
        let h = TestTemp.dir("skill")
        try FileManager.default.createDirectory(at: h, withIntermediateDirectories: true)
        return (h, ["HOME": h.path])
    }

    let skill = "---\nname: bratty\n---\n<!-- bratty-managed -->\nbody\n"

    @Test func shippedFilesAreMarked() throws {
        for item in ManagedFile.Item.allCases {
            let file = item == .piExtension ? "App/Resources/agents/pi/bratty.ts" : "skills/bratty/SKILL.md"
            let text = try String(contentsOf: repo.appendingPathComponent(file), encoding: .utf8)
            #expect(ManagedFile.isManaged(text, item))
        }
    }

    /// Agents refuse a skill whose name is not a-z, 0-9 and hyphens, or is not its folder's name.
    @Test func shippedSkillNameIsValid() throws {
        let text = try String(contentsOf: repo.appendingPathComponent("skills/bratty/SKILL.md"), encoding: .utf8)
        let name = text.split(separator: "\n").first { $0.hasPrefix("name:") }?.dropFirst(5).trimmingCharacters(in: .whitespaces)
        for item in [ManagedFile.Item.claudeSkill, .sharedSkill] {
            let folder = URL(fileURLWithPath: item.destination(environment: ["HOME": "/h"])).deletingLastPathComponent()
            #expect(name == folder.lastPathComponent)
        }
        #expect(name?.wholeMatch(of: /[a-z0-9]+(-[a-z0-9]+)*/) != nil)
    }

    @Test func destinationsHonourClaudeConfigDir() {
        let env = ["HOME": "/h", "CLAUDE_CONFIG_DIR": "/c/"]
        #expect(ManagedFile.Item.claudeSkill.destination(environment: env) == "/c/skills/bratty/SKILL.md")
        #expect(ManagedFile.Item.sharedSkill.destination(environment: env) == "/h/.agents/skills/bratty/SKILL.md")
        #expect(ManagedFile.Item.piExtension.destination(environment: env) == "/h/.pi/agent/extensions/bratty.ts")
    }

    @Test func installUpdateUninstall() throws {
        let (_, env) = try home()
        let plan = try ManagedFile.planInstall(.claudeSkill, content: skill, environment: env)
        #expect(plan.before == nil && plan.changed && !plan.outsideRoot)
        try ManagedFile.apply(plan)
        #expect(try !ManagedFile.planInstall(.claudeSkill, content: skill, environment: env).changed)
        try ManagedFile.apply(ManagedFile.planInstall(.claudeSkill, content: skill + "more\n", environment: env))
        try ManagedFile.apply(ManagedFile.planUninstall(.claudeSkill, environment: env))
        #expect(!FileManager.default.fileExists(atPath: (plan.path as NSString).deletingLastPathComponent))
        #expect(try !ManagedFile.planUninstall(.claudeSkill, environment: env).changed)
    }

    @Test func foreignFileIsNeverTouched() throws {
        let (_, env) = try home()
        let path = ManagedFile.Item.sharedSkill.destination(environment: env)
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try "mine, mentions <!-- bratty-managed --> inline\n".write(toFile: path, atomically: true, encoding: .utf8)
        #expect(throws: ManagedFile.Failure.foreign(path)) {
            try ManagedFile.planInstall(.sharedSkill, content: skill, environment: env)
        }
        #expect(throws: ManagedFile.Failure.foreign(path)) { try ManagedFile.planUninstall(.sharedSkill, environment: env) }
    }

    @Test func linkOutsideConfigNeedsConfirmation() throws {
        let (h, env) = try home()
        let other = TestTemp.dir("dotfiles")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: h.appendingPathComponent(".claude"), withDestinationURL: other)
        let plan = try ManagedFile.planInstall(.claudeSkill, content: skill, environment: env)
        #expect(plan.outsideRoot && plan.realPath.hasSuffix("/skills/bratty/SKILL.md") && plan.realPath != plan.path)
        #expect(throws: ManagedFile.Failure.outsideConfig(plan.realPath)) { try ManagedFile.apply(plan) }
        try ManagedFile.apply(plan, allowOutside: true)
        #expect(FileManager.default.fileExists(atPath: other.appendingPathComponent("skills/bratty/SKILL.md").path))
    }

    @Test func changedSincePlannedWritesNothing() throws {
        let (_, env) = try home()
        let plan = try ManagedFile.planInstall(.piExtension, content: "// bratty-managed\n", environment: env)
        try ManagedFile.apply(plan)
        #expect(throws: ManagedFile.Failure.changedSincePlanned(plan.path)) { try ManagedFile.apply(plan) }
    }

    // MARK: Hook events and the update offer

    @Test func newEventsAreInstalled() {
        for e in ["Interrupt", "PreCompact", "PostCompact", "PostModelSwitch"] { #expect(HookInstaller.events.contains(e)) }
        for e in ["PreCompact", "PostCompact"] { #expect(CodexHookInstaller.events.contains(e)) }
        for e in HookInstaller.events + CodexHookInstaller.events { #expect(HookEvent.Kind(rawValue: e) != nil) }
    }

    @Test func incompleteEventListNeedsUpdate() throws {
        for target in [HookInstaller.Target.claude, CodexHookInstaller.target] {
            var old = target
            old.events.removeAll { $0 == "PreCompact" }
            let text = try HookInstaller.install(into: nil, hookPath: "/a/bratty-hook", target: old)
            let cmd = HookInstaller.command(hookPath: "/a/bratty-hook", argument: target.argument)
            let s = try HookInstaller.status(of: text, target: target)
            #expect(s.needsUpdate(command: cmd) && s.commands == [cmd])
            let done = try HookInstaller.install(into: text, hookPath: "/a/bratty-hook", target: target)
            #expect(try !HookInstaller.status(of: done, target: target).needsUpdate(command: cmd))
            #expect(try HookInstaller.status(of: done, target: target).needsUpdate(command: cmd + "x"))
            #expect(try !HookInstaller.status(of: nil, target: target).needsUpdate(command: cmd))
            #expect(HookInstaller.updateOfferKey(hookPath: "/a", target: old)
                    != HookInstaller.updateOfferKey(hookPath: "/a", target: target))
        }
    }

    func send(_ a: inout PaneAgent, _ name: String, agentID: String? = nil) -> AgentTransition {
        var e = HookEvent(paneID: "p", name: name)
        e.agentID = agentID
        return a.handle(e, focused: false)
    }

    @Test func compaction() {
        var a = PaneAgent()
        _ = send(&a, "UserPromptSubmit")
        _ = send(&a, "PreCompact")
        #expect(a.state == .running && a.compacting)
        _ = send(&a, "PostCompact")
        #expect(a.state == .running && !a.compacting)
        _ = send(&a, "Stop")
        // /compact by hand after the turn: running, then back, without a second alert.
        #expect(send(&a, "PreCompact").to == .running)
        let t = send(&a, "PostCompact")
        #expect(t.to == .done && t.alert == nil && !a.compacting)
        _ = send(&a, "PreCompact", agentID: "sub")
        #expect(a.state == .done && !a.compacting)
        // A missed PostCompact ends with the next prompt or an interrupt.
        _ = send(&a, "PreCompact")
        _ = send(&a, "Interrupt")
        #expect(a.state == .idle && !a.compacting)
    }

    @Test func modelSwitchCarriesTheModelAndKeepsState() throws {
        let e = try HookEvent(paneID: "p", payload: ["hook_event_name": "PostModelSwitch", "new_model": "m2"])
        #expect(e.kind == .postModelSwitch && e.model == "m2")
        var a = PaneAgent()
        _ = send(&a, "UserPromptSubmit")
        #expect(a.handle(e, focused: false).to == .running)
    }
}
