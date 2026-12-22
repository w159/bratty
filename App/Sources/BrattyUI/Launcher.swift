import AppKit
import BrattyPrivateFile

// The menu of the titlebar's + and of a right-click on the sidebar's empty space.

/// Which coding agents the login shell finds (a Finder-launched app's PATH is not the shell's).
/// Probed off the main thread and cached; a failed or timed-out probe is tried again on the next ask.
@MainActor
enum AgentTools {
    nonisolated static let names = ["claude", "codex", "omp", "pi"]
    /// nil until a probe has answered.
    static var found: [String: String]?
    private static var probing = false

    /// The agent's absolute path; its bare name when the shell has it as an alias or function.
    /// nil: not installed, or not probed yet.
    static func path(for name: String) -> String? { found?[name] }

    /// What a new shell is typed to start `name`: the probed path, else the name (an alias or
    /// function only expands unquoted).
    static func command(for name: String) -> String {
        guard let path = path(for: name), path.hasPrefix("/") else { return name }
        let plain = path.allSatisfy { $0.isLetter || $0.isNumber || "/._-".contains($0) }
        return plain ? path : ClaudeCommand.shellQuote(path)
    }

    /// `again`: probe even with an answer, so a newly installed agent shows without a restart.
    static func refresh(again: Bool = false) {
        guard found == nil || again, !probing else { return }
        probing = true
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        DispatchQueue.global(qos: .utility).async {
            let result = probe(shell: shell, timeout: 10)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    probing = false
                    if let result, again || found == nil { found = result }
                }
            }
        }
    }

    /// `command -v` in a login, interactive shell. Blocks: never call it on the main thread. The
    /// output goes to a file, so a background job an rc file leaves behind can't hold it open.
    nonisolated static func probe(shell: String, timeout: TimeInterval) -> [String: String]? {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-probe-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: out.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = try? FileHandle(forUpdating: out) else { return nil }
        // Unlinked at once: a quit while the shell is still running leaves nothing in the temp dir.
        try? FileManager.default.removeItem(at: out)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-lic", names.map { "command -v \($0)" }.joined(separator: "; ")]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return nil }
        guard done.wait(timeout: .now() + timeout) == .success else {
            kill(process.processIdentifier, SIGKILL)  // an interactive shell ignores SIGTERM
            return nil
        }
        guard (try? handle.seek(toOffset: 0)) != nil, let data = try? handle.readToEnd() else { return nil }
        var found: [String: String] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init) {
            // A path, `alias name=…`, or a function's bare name; anything else is rc-file noise.
            let alias = line.hasPrefix("alias ") ? String(line.dropFirst(6).prefix { $0 != "=" }) : line
            let name = line.hasPrefix("/") ? (line as NSString).lastPathComponent : alias
            if names.contains(name) { found[name] = line.hasPrefix("/") ? line : name }
        }
        return found
    }
}

enum Launcher {
    /// Whose `.ssh/config` the menu lists (tests point it elsewhere).
    @MainActor static var home = FileManager.default.homeDirectoryForCurrentUser
}

extension BrattyController {
    func launcherMenu() -> [RowMenuItem?] {
        AgentTools.refresh()
        var agents: [RowMenuItem?] = AgentTools.names.filter { AgentTools.path(for: $0) != nil }.map { name in
            RowMenuItem(name) { [weak self] in self?.newWorkspace(command: AgentTools.command(for: name)) }
        }
        if agents.isEmpty {
            var none = RowMenuItem(AgentTools.found == nil ? "Looking for Agents..." : "None Found") {}
            none.enabled = false
            agents = [none]
        }
        var hosts: [RowMenuItem?] = SSHConfigHosts.hosts(home: Launcher.home).map { host in
            RowMenuItem(host) { [weak self] in self?.openSSHWorkspace(host) }
        }
        if !hosts.isEmpty { hosts.append(nil) }
        hosts.append(RowMenuItem("Other...") { [weak self] in self?.askSSHHost() })
        var menu: [RowMenuItem?] = [
            RowMenuItem("New Project...") { [weak self] in self?.chooseProjectFolder() },
            RowMenuItem("New Coding Agent", children: agents),
            RowMenuItem("New Terminal") { [weak self] in self?.newWorkspace() },
            RowMenuItem("New SSH Host", children: hosts),
        ]
        let unowned = tmux.unowned(open: Set(model.workspaces.map(\.id)))
        if !unowned.isEmpty {
            menu.append(nil)
            menu.append(RowMenuItem("Other tmux Sessions", children: unowned.map { session in
                let actions = [("Watch", tmux.watchArguments(session)), ("Attach", tmux.attachArguments(session))]
                return RowMenuItem(TmuxMenu.title(session, now: Date()), children: actions.compactMap { name, argv in
                    argv.map { argv in
                        RowMenuItem(name) { [weak self] in self?.runInSplit(TmuxMonitor.commandLine(argv)) }
                    }
                })
            }))
        }
        return menu
    }

    /// `line` typed into a new split beside `pane` (nil: the focused one).
    func runInSplit(_ line: String, from pane: Pane? = nil) {
        guard let pane = pane ?? model.selected?.focusedPane else { return }
        split(pane, .right, followSSH: false, command: line)
    }

    /// A new workspace running `ssh` to `host`. False (nothing opened): not a usable host name.
    @discardableResult
    func openSSHWorkspace(_ host: String) -> Bool {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard SSHConfigHosts.isValidHost(host) else { return false }
        let line = "ssh -- " + ClaudeCommand.shellQuote(host)
        // reportAsGhostty: the far host may not know xterm-ghostty (as `sshFollowInput`).
        newWorkspace(command: settings.reportAsGhostty ? "TERM=xterm-256color " + line : line)
        return true
    }

    private func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "Choose the project folder"
        panel.prompt = "Open"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        newWorkspace(cwd: url.path)
    }

    private func askSSHHost() {
        let alert = NSAlert()
        alert.messageText = "New SSH Host"
        alert.informativeText = "A host name or user@host."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.setAccessibilityLabel("Host")
        alert.accessoryView = field
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn, !openSSHWorkspace(field.stringValue) else { return }
        let bad = NSAlert()
        bad.messageText = "Not a usable host name"
        bad.informativeText = "It can't be empty, start with \"-\" or contain control characters."
        bad.runModal()
    }
}
