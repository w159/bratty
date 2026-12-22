import AppKit
import BrattyHooks

/// Install / uninstall the Bratty skill (Claude Code; Codex and others via ~/.agents) and pi's
/// status extension: the real path and the file are shown first (BrattyHooks.ManagedFile).
public enum SkillSetup {
    /// The bundle's `agents` folder (App/scripts/bundle.sh copies it).
    static var resources: URL? { Bundle.main.resourceURL?.appendingPathComponent("agents", isDirectory: true) }

    public static func content(_ item: ManagedFile.Item) -> String? {
        resources.flatMap { try? String(contentsOf: $0.appendingPathComponent(item.resource), encoding: .utf8) }
    }

    /// For the Bratty menu and Settings: title and action (target: the BrattyController).
    @MainActor public static func menuEntries() -> [(title: String, action: Selector)] {
        [
            ("Install Bratty Skill for Claude Code…", #selector(BrattyController.installClaudeSkillMenu(_:))),
            ("Uninstall Bratty Skill for Claude Code…", #selector(BrattyController.uninstallClaudeSkillMenu(_:))),
            ("Install Bratty Skill for Codex…", #selector(BrattyController.installSharedSkillMenu(_:))),
            ("Uninstall Bratty Skill for Codex…", #selector(BrattyController.uninstallSharedSkillMenu(_:))),
            ("Install pi Extension…", #selector(BrattyController.installPiExtensionMenu(_:))),
            ("Uninstall pi Extension…", #selector(BrattyController.uninstallPiExtensionMenu(_:))),
        ]
    }

    static func name(_ item: ManagedFile.Item) -> String {
        switch item {
        case .claudeSkill: return "the Bratty skill for Claude Code"
        case .sharedSkill: return "the Bratty skill for Codex"
        case .piExtension: return "Bratty’s pi extension"
        }
    }
}

extension BrattyController {
    func presentAgentFile(_ item: ManagedFile.Item, install: Bool) {
        guard !headless else { return }
        let name = SkillSetup.name(item)
        func say(_ message: String, _ detail: String = "") {
            let a = NSAlert()
            a.messageText = message
            a.informativeText = detail
            a.beginSheetModal(for: window)
        }
        let plan: ManagedFile.Plan
        do {
            if install {
                guard let text = SkillSetup.content(item) else {
                    return say("Can’t install \(name)", "This copy of Bratty has no bundled file for it.")
                }
                plan = try ManagedFile.planInstall(item, content: text)
            } else {
                plan = try ManagedFile.planUninstall(item)
            }
        } catch {
            return say("Can’t \(install ? "install" : "uninstall") \(name)", "\(error)")
        }
        guard plan.changed else { return say(install ? "Already installed" : "Nothing to uninstall", abbreviateHome(plan.path)) }

        let a = NSAlert()
        a.messageText = "\(install ? (plan.before == nil ? "Install" : "Update") : "Uninstall") \(name)?"
        var detail = plan.before == plan.after ? "" : "\(install ? "Writes" : "Removes") \(abbreviateHome(plan.path))."
        if let old = plan.legacy { detail += "\(detail.isEmpty ? "" : " ")Removes the old \(abbreviateHome(old))." }
        if plan.outsideRoot {
            detail += "\n\nThat path is a link. The real file is \(plan.realPath), outside \(abbreviateHome(item.root()))."
            a.alertStyle = .warning
        }
        a.informativeText = detail
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 460, height: 220)
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            text.string = plan.after.map { after in
                plan.before.map { HooksSetup.diff(path: plan.path, before: $0, after: after) } ?? after
            } ?? plan.before ?? ""
        }
        a.accessoryView = scroll
        a.addButton(withTitle: install ? "Install" : "Uninstall")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .alertFirstButtonReturn else { return }
            do {
                try ManagedFile.apply(plan, allowOutside: true)
            } catch {
                // After this sheet has gone (one sheet at a time).
                DispatchQueue.main.async {
                    let failed = NSAlert()
                    failed.messageText = "Couldn’t \(install ? "install" : "uninstall") \(name)"
                    failed.informativeText = "\(error)"
                    if let w = self?.window { failed.beginSheetModal(for: w) }
                }
            }
            self?.focusCurrent()
        }
    }

    @objc func installClaudeSkillMenu(_ sender: Any?) { presentAgentFile(.claudeSkill, install: true) }
    @objc func uninstallClaudeSkillMenu(_ sender: Any?) { presentAgentFile(.claudeSkill, install: false) }
    @objc func installSharedSkillMenu(_ sender: Any?) { presentAgentFile(.sharedSkill, install: true) }
    @objc func uninstallSharedSkillMenu(_ sender: Any?) { presentAgentFile(.sharedSkill, install: false) }
    @objc func installPiExtensionMenu(_ sender: Any?) { presentAgentFile(.piExtension, install: true) }
    @objc func uninstallPiExtensionMenu(_ sender: Any?) { presentAgentFile(.piExtension, install: false) }
}
