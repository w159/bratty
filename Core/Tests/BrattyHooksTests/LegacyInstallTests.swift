import Foundation
import Testing
@testable import BrattyHooks

/// What lmux installed (hook entries, skill files, the pi extension) is ours: replaced, never doubled.
@Suite struct LegacyInstallTests {
    let fm = FileManager.default
    let hook = "/Applications/Bratty.app/Contents/Resources/bin/bratty-hook"

    func oldCommand(marked: Bool) -> String {
        let q = "'/Applications/lmux.app/Contents/Resources/bin/lmux-hook'"
        return "[ -n \\\"$LMUX_PANE_ID\\\" ] && [ -x \(q) ] && exec \(q); exit 0" + (marked ? " # lmux-managed" : "")
    }

    func settings(marked: Bool) -> String {
        """
        {
          "hooks": {
            "Stop": [
              {"hooks": [{"type": "command", "command": "\(oldCommand(marked: marked))"}]},
              {"hooks": [{"type": "command", "command": "sh /mine/my-lmux-hook.sh"}]}
            ]
          }
        }

        """
    }

    /// An entry that runs lmux-hook without lmux's marker was written by hand: never touched.
    @Test func unmarkedEntriesThatRunTheOldHookAreTheUsers() throws {
        let before = settings(marked: false)
        let status = try HookInstaller.status(of: before)
        #expect(status.commands.isEmpty && !status.installedByLmux)
        let after = try HookInstaller.install(into: before, hookPath: hook)
        #expect(after.contains("lmux.app") && after.contains("my-lmux-hook.sh"))
        #expect(try HookInstaller.uninstall(from: before) == before)
        #expect(try #require(try HookInstaller.uninstall(from: after)).contains("lmux.app"))
    }

    @Test func oldHookEntriesAreReplacedAndRemoved() throws {
        let before = settings(marked: true)
        #expect(try HookInstaller.status(of: before).needsUpdate(command: HookInstaller.command(hookPath: hook)))
        #expect(try HookInstaller.status(of: before).installedByLmux)
        #expect(try !HookInstaller.status(of: HookInstaller.install(into: before, hookPath: hook)).installedByLmux)
        let after = try HookInstaller.install(into: before, hookPath: hook)
        #expect(!after.contains("lmux.app"))
        #expect(after.contains("my-lmux-hook.sh"))
        #expect(try HookInstaller.status(of: after).commands == [HookInstaller.command(hookPath: hook)])
        #expect(after.components(separatedBy: "# bratty-managed").count - 1 == HookInstaller.events.count)
        let removed = try #require(try HookInstaller.uninstall(from: before))
        #expect(!removed.contains("lmux.app") && removed.contains("my-lmux-hook.sh"))
    }

    /// With no record of the file from before lmux, uninstall still leaves no lmux entry behind.
    @Test func uninstallNeverRestoresOldEntries() throws {
        let dir = TestTemp.dir("legacy-hooks")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("settings.json").path
        let pristine = dir.appendingPathComponent("pristine")
        try Data(settings(marked: true).utf8).write(to: URL(fileURLWithPath: path))
        try HookInstaller.apply(HookInstaller.planInstall(settingsPath: path, hookPath: hook), pristineDirectory: pristine)
        try HookInstaller.apply(HookInstaller.planUninstall(settingsPath: path, pristineDirectory: pristine),
                                pristineDirectory: pristine)
        let text = try #require(try HookInstaller.read(path))
        #expect(!text.contains("lmux.app") && !text.contains("managed") && text.contains("my-lmux-hook.sh"))
    }

    func home() throws -> (URL, [String: String]) {
        let h = TestTemp.dir("legacy-files")
        try fm.createDirectory(at: h, withIntermediateDirectories: true)
        return (h, ["HOME": h.path])
    }

    func content(_ item: ManagedFile.Item) -> String { "body\n\(item.marker)\n" }

    func putOld(_ item: ManagedFile.Item, _ env: [String: String], marked: Bool = true) throws -> String {
        let path = item.legacyDestination(environment: env)
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let marker = item == .piExtension ? "// lmux-managed" : "<!-- lmux-managed -->"
        try Data("old\n\(marked ? marker : "mine")\n".utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    @Test(arguments: ManagedFile.Item.allCases)
    func installReplacesTheOldFile(item: ManagedFile.Item) throws {
        let (_, env) = try home()
        let old = try putOld(item, env)
        let plan = try ManagedFile.planInstall(item, content: content(item), environment: env)
        #expect(plan.changed && plan.legacy == old)
        try ManagedFile.apply(plan)
        #expect(!fm.fileExists(atPath: old))
        #expect(try HookInstaller.read(plan.path) == content(item))
        if item != .piExtension { #expect(!fm.fileExists(atPath: (old as NSString).deletingLastPathComponent)) }
        #expect(try !ManagedFile.planInstall(item, content: content(item), environment: env).changed)
    }

    @Test(arguments: ManagedFile.Item.allCases)
    func uninstallRemovesTheOldFile(item: ManagedFile.Item) throws {
        let (_, env) = try home()
        let old = try putOld(item, env)
        let plan = try ManagedFile.planUninstall(item, environment: env)
        #expect(plan.changed)
        try ManagedFile.apply(plan)
        #expect(!fm.fileExists(atPath: old) && !fm.fileExists(atPath: plan.path))
    }

    @Test func unmarkedOldFolderIsLeftAlone() throws {
        let (_, env) = try home()
        let old = try putOld(.claudeSkill, env, marked: false)
        let plan = try ManagedFile.planInstall(.claudeSkill, content: content(.claudeSkill), environment: env)
        #expect(plan.legacy == nil)
        try ManagedFile.apply(plan)
        try ManagedFile.apply(ManagedFile.planUninstall(.claudeSkill, environment: env))
        #expect(fm.fileExists(atPath: old))
    }
}
