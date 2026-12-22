import AppKit
import GhosttyKit
import BrattyTerminal
import WebKit
@testable import BrattyUI

// Part of `--browser-ssh`: no shared connection, "Connect Through", refused forwarding, names resolved by
// the proxy, and every way into a host tab. The fake ssh's `-N` is a process that just stays alive; a local
// SOCKS probe plays the server (only it can "resolve" the names). Nothing leaves this Mac.

private func unixSocket(_ path: String) {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8.prefix($0.count - 1)) }
    _ = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    close(fd)
}

/// Link previews, extensions, a page's own trust across "Connect Through", and the proxy switch.
@MainActor
private func checkReview(_ r: Report, pane: Pane, dir: URL, ssh: String, flag: (String, Bool) -> Void) async {
    r.section = "host tab review"
    func calls() -> String { (try? String(contentsOf: dir.appendingPathComponent("calls"), encoding: .utf8)) ?? "" }
    let d = SSHDestination(destination: "review@box")
    let browser = SSHBrowser(controlDirectory: "/tmp/ctl", environment: ["BRATTY_SSH_BIN": ssh])
    browser.listenerIsOurs = { _, _ in true }
    browser.portBusy = { _ in false }
    browser.pollInterval = .seconds(3600)
    browser.connectDeadline = .seconds(10)
    var asked: [UInt16] = []
    browser.confirmForward = { port, _ in asked.append(port); return false }
    var current: BrowserTab?
    browser.openTab = { _, store, badge in
        current = BrowserTab(dataStore: store ?? .nonPersistent(), via: badge, ssh: browser)
        return current
    }

    let suite = "bratty-apptest-ext-\(getpid())"
    let oldExtensions = BrowserTab.extensions
    BrowserTab.extensions = WebExtensions(stateDir: dir.appendingPathComponent("ext"),
                                          defaults: UserDefaults(suiteName: suite)!, dataStore: .nonPersistent())
    BrowserTab.extensions.setEnabled(true)
    defer {
        current?.didClose()
        browser.shutdown()
        BrowserTab.extensions = oldExtensions
        UserDefaults.standard.removePersistentDomain(forName: suite)
        flag("dead", false)
    }

    flag("dead", true)
    await browser.open(URL(string: "http://localhost:4000/")!, in: pane, destination: d)
    guard let tab = current, let web = tab.webView else { return r.check("a real host tab", false) }
    let plain = BrowserTab(dataStore: .nonPersistent(), ssh: browser)
    r.check("a host tab has no link preview, an ordinary one does",
            !web.allowsLinkPreview && plain.webView?.allowsLinkPreview == true)
    r.check("a host tab has no extensions, an ordinary one does", web.configuration.webExtensionController == nil
            && plain.webView?.configuration.webExtensionController != nil)
    r.check("and the settings say so", WebExtensions.hostTabNote.contains("ssh host"))
    plain.didClose()

    // A page's own request for a new port, then "Connect Through".
    try? FileManager.default.removeItem(at: dir.appendingPathComponent("calls"))
    tab.load(URL(string: "http://localhost:4001/")!, trusted: false)
    _ = await waitFor(10) { tab.failedURL?.port == 4001 && !tab.browserView.choiceButtons.isEmpty }
    tab.browserView.choiceButtons.first?.performClick(nil)
    _ = await waitFor(10) { !asked.isEmpty }
    await sleepMs(300)
    r.check("after Connect Through a page's port still asks, and No forwards nothing",
            asked == [4001] && !calls().contains("4001:localhost:4001"), "\(asked) \(calls())")
    tab.reloadOrStop()
    await sleepMs(500)
    r.check("nor does Reload on the refusal", !calls().contains("4001:localhost:4001"), calls())

    // Off, then on again while the host's queue is busy.
    let store = SSHBrowser.dataStore(for: d)
    var on = false
    browser.preferences = { LinkPreferences(proxy: on) }
    browser.proxySettingChanged()
    _ = await waitFor { store.proxyConfigurations.isEmpty }
    let busy = Task { await browser.serialized(d) { await sleepMs(500) } }
    await sleepMs(50)
    on = true
    browser.proxySettingChanged()
    r.check("turning the proxy on blocks at once", store.proxyConfigurations.count == 1)
    await busy.value
}

@MainActor
func checkUnshared(_ r: Report, c: BrattyController, pane: Pane, dir: URL, ssh: String, flag: (String, Bool) -> Void) async {
    r.section = "no shared connection"
    func url(_ s: String) -> URL { URL(string: s)! }
    func calls() -> String { (try? String(contentsOf: dir.appendingPathComponent("calls"), encoding: .utf8)) ?? "" }
    func masterPID() -> pid_t {
        pid_t((try? String(contentsOf: dir.appendingPathComponent("master.pid"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
    }
    func gone(_ pid: pid_t) async -> Bool { pid > 0 ? await waitFor { kill(pid, 0) != 0 } : false }

    let server = Probe(socks: true)
    server.page = "<title>server</title><body>server</body>"
    await sleepMs(300)
    let d = SSHDestination(destination: "dev@box", options: ["-p", "2222"])
    let browser = SSHBrowser(controlDirectory: "/tmp/ctl", environment: ["BRATTY_SSH_BIN": ssh])
    browser.listenerIsOurs = { _, _ in true }
    browser.portBusy = { _ in false }
    browser.freePort = { server.port }
    browser.pollInterval = .seconds(3600)
    browser.connectDeadline = .seconds(10)
    var current: BrowserTab?
    browser.openTab = { _, store, badge in
        current = BrowserTab(dataStore: store ?? .nonPersistent(), via: badge, ssh: browser)
        return current
    }
    var system: [URL] = []
    let oldOpen = GhosttyRuntime.openURL
    GhosttyRuntime.openURL = { system.append($0) }
    defer {
        GhosttyRuntime.openURL = oldOpen
        current?.didClose()
        browser.shutdown()
        flag("dead", false)
        flag("authfail", false)
        flag("prohibited", false)
    }
    func titles() -> [String] { current?.browserView.choiceButtons.map(\.title) ?? [] }
    func text() -> String { current?.browserView.errorLabel.stringValue ?? "" }
    func press(_ i: Int) {
        if let buttons = current?.browserView.choiceButtons, buttons.indices.contains(i) { buttons[i].performClick(nil) }
    }

    flag("dead", true)
    try? FileManager.default.removeItem(at: dir.appendingPathComponent("calls"))
    let wanted = url("http://wiki.server-only.invalid/start")
    await browser.open(wanted, in: pane, destination: d)
    r.check("no master: a host tab with the page, not the system browser", system.isEmpty
            && titles() == ["Connect Through dev@box", "Open on This Mac"] && text().contains("dev@box"), "\(titles()) \(system)")
    r.check("nothing left directly and nothing was started", server.connections == 0 && !calls().contains("\n-N\n"), calls())
    press(1)
    r.check("Open on This Mac opens it outside, only on that click", system == [wanted], "\(system)")
    system = []

    flag("authfail", true)
    press(0)
    _ = await waitFor(10) { text().contains("Permission denied") }
    r.check("Connect fails cleanly, with ssh's reason and what to do", text().contains("Permission denied")
            && text().contains("Run ssh") && titles().count == 2 && system.isEmpty && browser.owned.isEmpty, text())
    flag("authfail", false)

    press(0)
    _ = await waitFor(10) { current?.webView?.title == "server" }
    r.check("Connect works and the link loads through it", current?.webView?.title == "server" && titles().isEmpty, text())
    r.check("the server resolved the name (SOCKS carries it, not an address)",
            server.seen.contains("CONNECT wiki.server-only.invalid"), "\(server.seen)")
    let log = calls()
    let needed = ["-N", "ControlMaster=yes", "ControlPersist=no", "BatchMode=yes", "ConnectTimeout=15", "ForwardAgent=no",
                  "ForwardX11=no", "StrictHostKeyChecking=yes", "-p", "2222"]
    r.check("the background master's options", needed.allSatisfy { log.contains("\n\($0)\n") || log.hasPrefix("\($0)\n") }
            && !log.contains("StrictHostKeyChecking=no"), log)
    var pid = masterPID()
    r.check("it runs while the tab is open", pid > 0 && kill(pid, 0) == 0, "\(pid)")

    guard let tab = current, let web = tab.webView else { return r.check("a real host tab", false) }
    r.section = "entry points"
    for host in ["intranet", "db.internal", "printer.local", "10.1.2.3"] {
        let before = server.connections
        tab.load(url("http://\(host)/n"))
        _ = await waitFor(10) { server.connections > before && !web.isLoading }
        r.check("\(host) goes through the server", server.connections > before, "\(server.seen)")
    }
    tab.load(wanted)
    _ = await waitFor(10) { web.title == "server" && !web.isLoading }
    _ = try? await web.evaluateJavaScript(
        "var a=document.createElement('a');a.href='http://blank.server-only.invalid/';a.target='_blank';document.body.appendChild(a);a.click();1")
    _ = await waitFor(10) { server.seen.contains("CONNECT blank.server-only.invalid") }
    r.check("target=_blank stays in the host tab", server.seen.contains("CONNECT blank.server-only.invalid"), "\(server.seen)")
    _ = await waitFor(10) { !web.isLoading }
    _ = try? await web.evaluateJavaScript("window.open('http://popup.server-only.invalid/');1")
    _ = await waitFor(10) { server.seen.contains("CONNECT popup.server-only.invalid") }
    r.check("window.open stays in the host tab", server.seen.contains("CONNECT popup.server-only.invalid"), "\(server.seen)")
    let address = tab.browserView.address
    address.stringValue = "shortname/page"
    _ = address.sendAction(address.action, to: address.target)
    _ = await waitFor(10) { server.seen.contains("CONNECT shortname") }
    r.check("an internal name typed in the address bar goes to the server", server.seen.contains("CONNECT shortname"),
            "\(server.seen)")
    r.check("in an ordinary tab it is still a search",
            BrowserAddress.url(for: "shortname/page")?.host == "duckduckgo.com")
    let oldApp = SSHBrowser.applicationURL
    SSHBrowser.applicationURL = { _ in URL(fileURLWithPath: "/Apps/x") }
    r.check("another browser is offered as this Mac's network",
            !tab.externalChoices.isEmpty && tab.externalChoices.allSatisfy { $0.title.contains("This Mac") },
            "\(tab.externalChoices.map(\.title))")

    tab.didClose()
    r.check("closing the last tab ends the master", await gone(pid), "\(pid)")

    await browser.open(wanted, in: pane, destination: d)
    let previous = pid
    press(0)
    _ = await waitFor(10) { masterPID() > 0 && masterPID() != previous }
    pid = masterPID()
    browser.shutdown()
    r.check("quit ends the master", await gone(pid), "\(pid)")

    await browser.open(url("http://localhost:3999/"), in: pane, destination: d)
    r.check("localhost without a master: Connect only", titles() == ["Connect Through dev@box"], "\(titles())")
    r.check("a loopback page of a host is never handed to another browser",
            current?.externalChoices.isEmpty == true, "\(current?.externalChoices.map(\.title) ?? [])")
    SSHBrowser.applicationURL = oldApp
    current?.didClose()

    // MARK: refused forwarding
    r.section = "refused forwarding"
    flag("dead", false)
    flag("prohibited", true)
    server.drop = true
    await browser.open(url("http://closed.server-only.invalid/"), in: pane, destination: d)
    _ = await waitFor(15) { text().contains("AllowTcpForwarding") }
    r.check("the page names the server's refusal", text().contains("refused to forward")
            && text().contains("administratively prohibited"), text())
    r.check("and offers this Mac", titles() == ["Open on This Mac"] && system.isEmpty, "\(titles())")
    server.drop = false
    flag("prohibited", false)
    current?.didClose()
    browser.shutdown()

    // MARK: crash leftovers
    r.section = "leftover masters"
    let control = URL(fileURLWithPath: "/private/tmp/bratty-l\(getpid())")
    try? FileManager.default.createDirectory(at: control, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: control) }
    for name in ["b-dead", "other"] { unixSocket(control.appendingPathComponent(name).path) }
    FileManager.default.createFile(atPath: control.appendingPathComponent("b-file").path, contents: nil)
    try? FileManager.default.removeItem(at: dir.appendingPathComponent("calls"))
    await SSHBrowser(controlDirectory: control.path, environment: ["BRATTY_SSH_BIN": ssh]).endLeftoverMasters()
    let ended = calls().split(separator: "\n").map(String.init)
    r.check("only our b- sockets are told to exit",
            ended == ["-F", "none", "-S", control.path + "/b-dead", "-O", "exit", "--", "leftover", "----"], "\(ended)")

    // MARK: the ways in
    r.section = "entry points"
    var opened: [(tab: FakeTab, badge: String?)] = []
    browser.openTab = { _, _, badge in
        opened.append((FakeTab(), badge))
        return opened[opened.count - 1].tab
    }
    flag("dead", true)
    c.sshArgumentsProvider = { _ in ["ssh", "-p", "2222", "dev@box"] }
    c.installLinkRouting(browser)
    func asked() -> Bool { opened.last?.tab.asked.contains { $0.contains("shared connection") } == true }
    GhosttyRuntime.openTerminalURL("http://plain.server-only.invalid/", kind: GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN,
                                   window: nil, from: pane.surface)
    _ = await waitFor { opened.count == 1 && asked() }
    r.check("a clicked link", opened.count == 1 && asked() && system.isEmpty)
    UntrustedURLAlert.testHook = { _ in true }
    GhosttyRuntime.openTerminalURL("http://osc8.server-only.invalid/", kind: GHOSTTY_ACTION_OPEN_URL_KIND_OSC8,
                                   window: nil, from: pane.surface)
    _ = await waitFor { opened.count == 2 && asked() }
    r.check("an OSC 8 link", opened.count == 2 && asked() && system.isEmpty, "\(opened.count) \(system)")
    UntrustedURLAlert.testHook = nil

    c.openBrowserTab(in: pane)
    _ = await waitFor { opened.count == 3 && asked() }
    r.check("the globe button: a tab of the host with its badge", opened.count == 3 && opened.last?.badge == "dev@box" && asked())

    let files = SFTPFileSystem(destination: d, controlDirectory: "/tmp/ctl", environment: ["BRATTY_SFTP_BIN": "/usr/bin/false"])
    c.openRemoteFile(files, path: "/srv/notes.md")
    if let editor = c.contentPanes.lazy.compactMap({ $0.content as? RemoteEditor }).first {
        _ = editor.textView(editor.preview, clickedOnLink: url("http://notes.server-only.invalid/"), at: 0)
        _ = await waitFor { opened.count == 4 && asked() }
        r.check("that preview has no force-click link preview", editor.preview is NoLinkPreviewTextView,
                "\(type(of: editor.preview))")
        r.check("a link in a remote file's markdown preview", opened.count == 4 && asked() && system.isEmpty,
                "\(opened.count) \(system)")
    } else {
        r.check("a remote file opened", false)
    }
    var status = await c.sshShareStatus()
    r.check("the status line: not shared", status.contains("not shared"), status)
    c.sshArgumentsProvider = { _ in ["ssh", "dev@box"] }
    flag("dead", false)
    status = await c.sshShareStatus()
    r.check("the status line: shared", status.contains("is shared"), status)
    browser.shutdown()

    // An ssh that a script runs: the group's leader is the shell.
    let fake = dir.appendingPathComponent("s").appendingPathComponent("ssh")
    try? FileManager.default.createDirectory(at: fake.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? FileManager.default.createSymbolicLink(at: fake, withDestinationURL: URL(fileURLWithPath: "/bin/sleep"))
    let script = Process()
    script.executableURL = URL(fileURLWithPath: "/bin/sh")
    script.arguments = ["-c", "\"$0\" 30; true", fake.path]
    try? script.run()
    let group = script.processIdentifier
    _ = await waitFor { SSHSession.linkDestination(foregroundPID: group) != nil }
    r.check("ssh run by a script is found for links", SSHSession.linkDestination(foregroundPID: group)?.destination == "30"
            && SSHSession.destination(foregroundPID: group) == nil, "pgid \(getpgid(group)) of \(group)")
    if getpgid(group) == group { killpg(group, SIGKILL) } else { script.terminate() }

    await checkReview(r, pane: pane, dir: dir, ssh: ssh, flag: flag)

    r.section = "defaults"
    let plist = dir.appendingPathComponent("moved.plist")
    try? PropertyListSerialization.data(fromPropertyList: ["openLinksIn": "system"], format: .xml, options: 0).write(to: plist)
    for file in [dir.appendingPathComponent("new.plist"), plist] {
        let s = BrattySettings(url: file)
        r.check("sharing, ssh links and proxy on (\(file.lastPathComponent))",
                s.sshLinksInBrowser && s.sshBrowserProxy && s.sshConnectionSharing)
    }
}
