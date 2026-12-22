import AppKit
@testable import BrattyUI

/// New tabs and splits in an ssh workspace connect to the same host. No ssh runs: a pane's ssh argv comes
/// from the `sshArgumentsProvider` seam, and the sink pane program records what a new pane is fed.
@MainActor
func runSSHFollow() async -> Int32 {
    let r = Report()
    let c = makeController()
    r.section = "ssh-follow"
    func check(_ name: String, _ ok: Bool, _ detail: String = "") { r.check("[ssh-follow] " + name, ok, detail) }

    var sessions: [String: [String]] = [:]
    c.sshArgumentsProvider = { sessions[$0.id] }
    let was = c.settings.sshFollowNewTabs
    c.settings.sshFollowNewTabs = true
    defer { c.settings.sshFollowNewTabs = was }

    let host = ["ssh", "me@host"]
    let line = " ssh me@host\n"

    /// A fresh local workspace whose first pane runs `argv`.
    func workspace(_ argv: [String]?) async -> Pane {
        let pane = c.newWorkspace().focusedPane!
        sessions[pane.id] = argv
        _ = await sinks.waitReady(pane.id)
        return pane
    }
    /// Everything `pane`'s program was fed.
    func fed(_ pane: Pane?) async -> String {
        guard let pane, await sinks.waitReady(pane.id) else { return "<no pane>" }
        await sleepMs(350)
        return String(decoding: sinks.bytes(pane.id), as: UTF8.self)
    }
    func added(_ before: [Pane]) -> Pane? {
        c.model.selected!.panes.first { p in !before.contains { $0 === p } }
    }
    func expect(_ name: String, _ pane: Pane?, _ want: String) async {
        let got = await fed(pane)
        check(name, got == want, got.debugDescription)
    }

    // MARK: the command line

    func command(_ argv: [String], _ want: String?) {
        let got = SSHSession.session(forArguments: argv)?.command
        check("command for \(argv.joined(separator: " ").debugDescription)", got == want, got.debugDescription)
    }
    command(["ssh", "-p", "2222", "-i", "~/.ssh/id", "-L", "8080:localhost:80", "-o", "ControlMaster=auto",
             "-o", "ServerAliveInterval=30", "me@host", "uptime", "-a"],
            " ssh -p 2222 -i '~/.ssh/id' -o ServerAliveInterval=30 me@host\n")
    command(["/usr/bin/ssh", "-o", "ControlMaster=auto", "-o", "ControlPath=/x/%C", "-o", "ControlPersist=no", "-NfTn",
             "-W", "a:1", "-R", "1:a:2", "-D9000", "-M", "-S", "/s", "-o", "LocalForward=1 a:2", "-46ACXYv",
             "-J", "jump", "-F", "cfg", "-l", "me", "host", "-t", "--", "vim", "-p", "1"],
            " ssh -4 -6 -A -C -X -Y -v -J jump -F cfg -l me -t host\n")
    command(["ssh", "-o", "ProxyCommand=a; b", "host"], " ssh -o 'ProxyCommand=a; b' host\n")
    command(["ssh", "-i", "it's", "host"], " ssh -i 'it'\\''s' host\n")
    command(["ssh", "-i", "$(x)", "host"], " ssh -i '$(x)' host\n")
    command(["ssh", "-l", "user name", "host"], " ssh -l 'user name' host\n")
    command(["ssh", "a;b@host"], " ssh 'a;b@host'\n")
    command(["ssh", "-o", "User=a\nrm", "host"], nil)
    command(["ssh", "host", "echo", "a\u{1b}b"], nil)
    check("quoting user name@host", ClaudeCommand.shellQuote("user name@host") == "'user name@host'")

    // MARK: tabs and splits

    let p = await workspace(host)
    var before = c.model.selected!.panes
    await cmd("t", window: c.window)
    await expect("⌘T from an ssh pane types the ssh line", added(before), line)
    await expect("…and nothing goes to the pane it came from", p, "")

    for (name, shift) in [("split right", false), ("split down", true)] {
        let from = await workspace(host)
        before = c.model.selected!.panes
        await cmd("d", shift: shift, window: c.window)
        await expect("\(name) types the ssh line", added(before), line)
        await expect("\(name): nothing goes to the source", from, "")
    }

    var source = await workspace(["ssh", "-o", "User=a\nrm", "host"])
    await expect("a newline in an argument: a local tab", c.newTab(source), "")

    source = await workspace(host)
    let local = c.newTab(source, followSSH: false)!
    _ = await sinks.waitReady(local.id)
    await expect("a local pane follows the workspace's one destination", c.newTab(local), line)

    let second = c.newTab(local, followSSH: false)!
    sessions[second.id] = ["ssh", "other"]
    // `after:` names the source: without it the request comes from the leaf's shown tab (now `second`).
    await expect("two destinations, local source: local", c.newTab(local, after: local), "")
    await expect("two destinations, ssh source: its own", c.split(second, .right), " ssh other\n")

    source = await workspace(nil)
    await expect("no ssh in the workspace: local tab", c.newTab(source), "")
    await expect("no ssh in the workspace: local split", c.split(source, .down), "")

    source = await workspace(host)
    before = c.model.selected!.panes
    await cmd("b", option: true, window: c.window)
    let content = added(before)
    check("a content tab is open", content != nil && content?.content != nil)
    if let content { await expect("a content tab follows the workspace's one session", c.newTab(content), line) }

    // MARK: the setting, New Local Tab, new workspaces

    func menuItem(_ pane: Pane) -> NSMenuItem? { c.tabMenu(for: pane).items.first { $0.title == "New Local Tab" } }

    source = await workspace(host)
    c.settings.sshFollowNewTabs = false
    check("setting off: no New Local Tab", menuItem(source) == nil)
    await expect("setting off: local tab", c.newTab(source), "")
    c.settings.sshFollowNewTabs = true

    before = c.model.selected!.panes
    let item = menuItem(source)
    check("New Local Tab is offered in an ssh workspace, without a shortcut", item != nil && item?.keyEquivalent == "")
    if let item, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
    await expect("New Local Tab opens a local shell", added(before), "")

    let plain = await workspace(nil)
    check("no New Local Tab without ssh", menuItem(plain) == nil)

    _ = await workspace(host)
    await expect("a new workspace is local", c.newWorkspace().focusedPane, "")

    return finish(r, c)
}
