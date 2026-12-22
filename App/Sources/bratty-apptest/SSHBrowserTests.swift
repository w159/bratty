import AppKit
import GhosttyKit
import BrattyTerminal
import Network
@preconcurrency import WebKit
@testable import BrattyUI

// `bratty-apptest --browser-ssh`: links from ssh panes. A fake ssh (BRATTY_SSH_BIN) logs its argv; nothing
// connects anywhere and no browser is opened.

private let fakeSSH = #"""
#!/bin/sh
here=$(dirname "$0")
{ printf '%s\n' "$@"; echo ----; } >> "$here/calls"
case "$1 $2" in
  "-O check")
    case "$4" in
      ControlPath=*/b-*)
        kill -0 "$(cat "$here/master.pid" 2>/dev/null || echo 999999)" 2>/dev/null || exit 255
        echo "Master running (pid=$(cat "$here/master.pid"))" >&2; exit 0 ;;
    esac
    [ -f "$here/dead" ] && { echo "Control socket connect: No such file or directory" >&2; exit 255; }
    echo "Master running (pid=$(cat "$here/pid" 2>/dev/null || echo 4242))" >&2 ;;
  "-G -o") echo "user me"; echo "controlpath /tmp/bratty-fake/sock" ;;
  "-N -a")
    [ -f "$here/authfail" ] && { echo "dev@box: Permission denied (publickey,password)." >&2; exit 255; }
    echo $$ > "$here/master.pid"; exec /bin/sleep 300 ;;
  *) case " $* " in *" -W "*)
       [ -f "$here/prohibited" ] && { echo "channel 0: open failed: administratively prohibited: open failed" >&2; exit 255; }
       exit 0 ;;
     esac
     [ -f "$here/refuse" ] && { echo "mux_client_forward: forwarding request failed" >&2; exit 255; } ;;
esac
exit 0
"""#

@MainActor
final class FakeTab: SSHBrowserTab {
    var loaded: [URL] = []
    var problems: [String] = []
    func load(_ url: URL, trusted: Bool) { loaded.append(url) }
    var failedTrusted = false
    var askedURLs: [URL?] = []
    func showProblem(_ reason: String, for url: URL) { problems.append(reason) }
    var rules: [String] = []
    var refused: [String] = []
    func protect(_ list: WKContentRuleList) { rules.append(list.identifier) }
    func refuse(_ reason: String) { refused.append(reason) }
    func refreshBadge() {}
    var asked: [String] = []
    func showChoices(_ text: String, for url: URL?, _ choices: [LinkChoice]) {
        asked.append(text)
        askedURLs.append(url)
    }
    func clearProblem() {}
}

/// A SOCKS5 or plain HTTP listener that records what reached it (the loopback / proxy probe).
final class Probe: @unchecked Sendable {
    let listener: NWListener
    var seen: [String] = []
    var connections = 0
    var page = "ok"
    var redirect: String?
    /// The proxy accepts and then drops the connection, as ssh does when the server refuses the channel.
    var drop = false
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init(socks: Bool) {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try! NWListener(using: p)
        listener.newConnectionHandler = { [weak self] c in
            c.start(queue: .main)
            self?.connections += 1
            if socks { self?.greet(c) } else { self?.http(c) }
        }
        listener.start(queue: .main)
    }

    private func read(_ c: NWConnection, _ then: @escaping ([UInt8]) -> Void) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { d, _, _, _ in if let d { then(Array(d)) } }
    }
    private func http(_ c: NWConnection) {
        read(c) { b in
            self.seen.append(String(decoding: b.prefix { $0 != 13 }, as: UTF8.self))
            let path = String(decoding: b.prefix { $0 != 13 }, as: UTF8.self)
            var answer = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nAccess-Control-Allow-Origin: *\r\n"
                + "Content-Length: \(self.page.utf8.count)\r\nConnection: close\r\n\r\n\(self.page)"
            if let to = self.redirect, path.hasPrefix("GET /go ") {
                answer = "HTTP/1.1 302 Found\r\nLocation: \(to)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            }
            c.send(content: Data(answer.utf8), completion: .contentProcessed { _ in c.cancel() })
        }
    }
    private func greet(_ c: NWConnection) {
        read(c) { _ in
            c.send(content: Data([5, 0]), completion: .contentProcessed { _ in })
            self.read(c) { r in
                guard r.count > 6 else { return }
                let host = r[3] == 3 ? String(decoding: r[5..<(5 + Int(r[4]))], as: UTF8.self) : "address"
                self.seen.append("CONNECT \(host)")
                c.send(content: Data([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]), completion: .contentProcessed { _ in })
                if self.drop { c.cancel() } else { self.http(c) }
            }
        }
    }
}

/// Real WebKit, real local servers: what a page in a host tab can reach on this Mac.
@MainActor
private func checkLoopbackBlock(_ r: Report, pane: Pane, ssh: String, flag: (String, Bool) -> Void) async {
    r.section = "loopback block"
    func url(_ s: String) -> URL { URL(string: s)! }
    let forwarded = Probe(socks: false), secret = Probe(socks: false)
    await sleepMs(300)
    let d = SSHDestination(destination: "rules@box")
    let browser = SSHBrowser(controlDirectory: "/tmp/ctl", environment: ["BRATTY_SSH_BIN": ssh])
    browser.listenerIsOurs = { _, _ in true }
    browser.portBusy = { _ in false }
    browser.pollInterval = .milliseconds(200)
    var asked: [UInt16] = []
    browser.confirmForward = { port, _ in asked.append(port); return false }
    var tab: BrowserTab?
    browser.openTab = { _, store, badge in
        tab = BrowserTab(dataStore: store!, via: badge, ssh: browser)
        return tab
    }
    var system: [URL] = []
    let oldOpen = GhosttyRuntime.openURL
    GhosttyRuntime.openURL = { system.append($0) }
    defer {
        GhosttyRuntime.openURL = oldOpen
        tab?.didClose()
        browser.shutdown()
    }
    let s = secret.port, f = forwarded.port
    forwarded.page = "<title>host</title><body>host</body>"
    forwarded.redirect = "http://127.0.0.1:\(s)/redirected"
    await browser.open(url("http://localhost:\(f)/"), in: pane, destination: d)
    guard let tab, let web = tab.webView else { return r.check("a real host tab", false) }
    _ = await waitFor(10) { web.title == "host" && !web.isLoading }
    r.check("the forwarded page loads", web.title == "host", web.title ?? "")

    /// Every way a page can reach a port: fetch, image, iframe, websocket, beacon, worker, preconnect, redirect.
    func attack(_ port: UInt16) -> String {
        var js = ""
        for h in ["localhost", "127.0.0.1", "a.localhost", "localhost.", "127.1", "0.0.0.0", "[::1]", "[::ffff:127.0.0.1]", "u:p@127.0.0.1"] {
            js += "fetch('http://\(h):\(port)/f').catch(()=>{});"
                + "try{new WebSocket('ws://\(h):\(port)/w')}catch(e){};"
        }
        return js + "var i=document.createElement('iframe');i.src='http://127.0.0.1:\(port)/i';document.body.appendChild(i);"
            + "new Image().src='http://localhost:\(port)/img';"
            + "navigator.sendBeacon('http://localhost:\(port)/b','x');"
            + "var l=document.createElement('link');l.rel='preconnect';l.href='http://127.0.0.1:\(port)';document.head.appendChild(l);"
            + "var w=new Worker(URL.createObjectURL(new Blob([\"fetch('http://127.0.0.1:\(port)/wf').catch(()=>{});"
            + "new WebSocket('ws://127.0.0.1:\(port)/ww')\"])));"
            + "fetch('http://localhost:\(f)/go').catch(()=>{});1"
    }
    func run(_ js: String) async { _ = try? await web.evaluateJavaScript(js) }
    await run(attack(s))
    await sleepMs(2000)
    r.check("an unforwarded port gets no connection at all", secret.connections == 0, "\(secret.connections) \(secret.seen)")
    var before = forwarded.seen.count
    await run("fetch('/ok').catch(()=>{});new WebSocket('ws://localhost:\(f)/ws');1")
    _ = await waitFor { forwarded.seen.count >= before + 2 }
    r.check("the forwarded port still works, fetch and websocket", forwarded.seen.contains { $0.hasPrefix("GET /ok ") }
            && forwarded.seen.contains { $0.hasPrefix("GET /ws ") }, "\(forwarded.seen)")

    // WebRTC does not pass content rules.
    let rtc = "typeof window.RTCPeerConnection"
    let hostRTC = (try? await web.evaluateJavaScript(rtc)) as? String
    r.check("a host tab has no peer connections", hostRTC == "undefined", hostRTC ?? "nil")
    let plain = BrowserTab(dataStore: .nonPersistent(), ssh: browser)
    let plainRTC = (try? await plain.webView?.evaluateJavaScript(rtc)) as? String
    r.check("an ordinary tab keeps them", plainRTC == "function", plainRTC ?? "nil")
    plain.didClose()
    let c = secret.connections
    await run("window.pc=new RTCPeerConnection({iceServers:[{urls:'turn:127.0.0.1:\(s)?transport=tcp',username:'u',credential:'p'}]});"
              + "pc.createDataChannel('x');pc.createOffer().then(o=>pc.setLocalDescription(o));1")
    await sleepMs(2000)
    r.check("WebRTC (TURN over TCP) gets no connection", secret.connections == c, "\(secret.connections - c)")

    await run("location.href='http://localhost:\(s)/nav';1")
    _ = await waitFor { !asked.isEmpty }
    await sleepMs(300)
    r.check("a page's navigation to a new port asks, and No means nothing", asked == [s] && secret.connections == c,
            "\(asked) \(secret.connections)")
    tab.goBack()
    await run("location.href='/go';1")
    await sleepMs(1000)
    r.check("a redirect from the forwarded server is that page's navigation (asked already: no again)",
            asked == [s] && secret.connections == c, "\(asked)")

    // A script's redirects to a work site: one window.
    tab.load(url("http://localhost:\(f)/"))
    _ = await waitFor(10) { web.title == "host" && !web.isLoading && tab.failedURL == nil }
    for _ in 0..<3 {
        await run("location.href='https://contoso.sharepoint.com/';1")
        await sleepMs(300)
    }
    await run("var a=document.createElement('a');a.href='https://contoso.sharepoint.com/b';document.body.appendChild(a);a.click();1")
    await sleepMs(300)
    r.check("a script opens the external browser once, fake clicks too", system.count == 1, "\(system)")

    // Proxy off: the badge tells the truth.
    r.check("badge on a loopback page", tab.browserView.via == "rules@box")
    var prefs = LinkPreferences(proxy: false)
    browser.preferences = { prefs }
    tab.refreshBadge()
    r.check("proxy off, loopback page: still via the host", tab.browserView.via == "rules@box")
    web.loadHTMLString("<title>away</title>", baseURL: url("https://example.invalid/"))
    _ = await waitFor(10) { web.title == "away" }
    await sleepMs(200)
    r.check("proxy off, another page: no badge", tab.browserView.via == nil, tab.browserView.via ?? "nil")
    prefs.proxy = true

    // The master dies: no navigation, and nothing is allowed.
    tab.load(url("http://localhost:\(f)/"))
    _ = await waitFor(10) { web.title == "host" && !web.isLoading }
    flag("dead", true)
    await sleepMs(1000)
    before = forwarded.connections
    await run("fetch('http://localhost:\(f)/dead').catch(()=>{});new WebSocket('ws://127.0.0.1:\(f)/dead');1")
    await sleepMs(1000)
    r.check("dead master: the once-forwarded port is blocked without a navigation", forwarded.connections == before,
            "\(forwarded.connections - before)")
    flag("dead", false)
}

@MainActor
func runSSHBrowser() async -> Int32 {
    let r = Report()
    r.section = "ssh links"
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("bratty-sshweb-\(UUID().uuidString)")
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let ssh = dir.appendingPathComponent("ssh").path
    fm.createFile(atPath: ssh, contents: Data(fakeSSH.utf8), attributes: [.posixPermissions: 0o755])
    let callsFile = dir.appendingPathComponent("calls")
    func calls() -> [[String]] {
        ((try? String(contentsOf: callsFile, encoding: .utf8)) ?? "").components(separatedBy: "----\n")
            .filter { !$0.isEmpty }.map { $0.split(separator: "\n").map(String.init) }
    }
    func reset() { try? fm.removeItem(at: callsFile) }
    func flag(_ name: String, _ on: Bool, _ text: String = "") {
        let f = dir.appendingPathComponent(name)
        if on { try? text.write(to: f, atomically: true, encoding: .utf8) } else { try? fm.removeItem(at: f) }
    }
    func url(_ s: String) -> URL { URL(string: s)! }

    let oldOpen = GhosttyRuntime.openURL, oldRouter = GhosttyRuntime.linkRouter
    let oldApp = SSHBrowser.applicationURL, oldLaunch = SSHBrowser.launch
    defer {
        GhosttyRuntime.openURL = oldOpen
        GhosttyRuntime.linkRouter = oldRouter
        SSHBrowser.applicationURL = oldApp
        SSHBrowser.launch = oldLaunch
        UntrustedURLAlert.testHook = nil
    }
    var system: [URL] = []
    GhosttyRuntime.openURL = { system.append($0) }
    var launched: [String] = []
    var installed: Set<String> = [SSHBrowser.edgeID, SSHBrowser.egoLiteID]
    SSHBrowser.applicationURL = { installed.contains($0) ? URL(fileURLWithPath: "/Apps/\($0)") : nil }
    SSHBrowser.launch = { u, app in launched.append("\(app.lastPathComponent) \(u.absoluteString)") }

    let browser = SSHBrowser(controlDirectory: "/tmp/ctl", environment: ["BRATTY_SSH_BIN": ssh])
    var prefs = LinkPreferences()
    var busy: Set<UInt16> = []
    var foreign: Set<UInt16> = []
    browser.preferences = { prefs }
    browser.pollInterval = .seconds(3600)
    browser.listenerIsOurs = { _, port in !foreign.contains(port) }
    browser.portBusy = { busy.contains($0) }
    let d = SSHDestination(destination: "dev@box", options: ["-p", "2222"])
    let other = SSHDestination(destination: "other")

    // MARK: rules

    for s in ["http://localhost:3000/a", "http://LOCALHOST.", "http://api.localhost", "http://127.0.0.1", "http://127.9.9.9",
              "http://0.0.0.0:80", "http://[::1]:80", "http://[::]", "http://127.1", "http://2130706433",
              "http://[::ffff:127.0.0.1]"] {
        r.check("loopback \(s)", LinkRules.isLoopback(url(s)))
    }
    for s in ["http://localhost.example.com", "http://128.0.0.1", "http://10.0.0.1", "http://[fe80::1]", "http://box"] {
        r.check("not loopback \(s)", !LinkRules.isLoopback(url(s)))
    }
    for s in ["https://login.microsoftonline.com/x", "https://contoso.sharepoint.com", "https://OUTLOOK.OFFICE.COM.",
              "https://teams.cloud.microsoft", "https://device.login.microsoftonline.com"] {
        r.check("work site \(s)", LinkRules.isWorkSite(url(s)))
    }
    r.check("look-alikes are not work sites", !LinkRules.isWorkSite(url("https://evilsharepoint.com"))
            && !LinkRules.isWorkSite(url("https://sharepoint.com.example.net"))
            && !LinkRules.isWorkSite(url("https://user@example.net/office.com")))
    let extra = ["*.corp.example", "https://crm.example.org/app", ""]
    for entry in ["corp.com/login", "corp.com:8443", "CORP.com:8443/x?y=1", "https://corp.com/a"] {
        r.check("external site \"\(entry)\" matches by host", LinkRules.isWorkSite(url("https://sso.corp.com/z"), extra: [entry])
                && !LinkRules.isWorkSite(url("https://corp.com.evil.test"), extra: [entry]))
    }
    r.check("the user's list", LinkRules.isWorkSite(url("https://a.corp.example"), extra: extra)
            && LinkRules.isWorkSite(url("https://crm.example.org"), extra: extra)
            && !LinkRules.isWorkSite(url("https://example.org"), extra: extra))

    // MARK: routing

    var route = await browser.route(url("http://localhost:3000"), destination: d)
    r.check("an ssh pane with a master: through the host", route == .host(d), "\(route)")
    r.check("the check is ssh -O check on the control path", calls().first == ["-O", "check", "-o", "ControlPath=/tmp/ctl/%C",
            "-o", "BatchMode=yes", "-p", "2222", "--", "dev@box"], "\(calls())")
    route = await browser.route(url("http://localhost:3000"), destination: nil)
    r.check("a local pane follows the setting (default: system)", route == .system, "\(route)")
    for (target, expected) in [(LinkTarget.bratty, LinkRoute.tab), (.edge, .edge), (.ego, .ego), (.system, .system)] {
        prefs.openLinksIn = target
        route = await browser.route(url("https://example.com"), destination: nil)
        r.check("openLinksIn \(target.rawValue)", route == expected, "\(route)")
    }
    // Still on `.system`: an ssh pane's links go through the host unless the switch is off.
    route = await browser.route(url("https://example.com"), destination: d)
    r.check("ssh links in Bratty (default): through the host, whatever openLinksIn says", route == .host(d), "\(route)")
    prefs.sshLinks = false
    for (target, expected) in [(LinkTarget.system, LinkRoute.system), (.bratty, .tab), (.edge, .edge)] {
        prefs.openLinksIn = target
        for address in ["https://example.com", "http://localhost:3000"] {
            route = await browser.route(url(address), destination: d)
            r.check("ssh links off, \(target.rawValue), \(address): follows the setting", route == expected, "\(route)")
        }
    }
    prefs.sshLinks = true
    prefs.openLinksIn = .bratty
    route = await browser.route(url("https://login.microsoftonline.com/common"), destination: d)
    r.check("a work site leaves Bratty even from an ssh pane", route == .system, "\(route)")
    prefs.openLinksIn = .edge
    route = await browser.route(url("https://x.sharepoint.com"), destination: d)
    r.check("a work site goes to Edge when that is the setting", route == .edge, "\(route)")
    installed = []
    r.check("not installed: hidden and not used", !SSHBrowser.isInstalled(SSHBrowser.edgeID)
            && !SSHBrowser.openInEdge(url("https://a.test")) && !SSHBrowser.openInEgoLite(url("https://a.test")))
    route = await browser.route(url("https://example.com"), destination: nil)
    r.check("a missing Edge falls back to the system browser", route == .system, "\(route)")
    installed = [SSHBrowser.edgeID, SSHBrowser.egoLiteID]
    SSHBrowser.openInEgoLite(url("https://a.test"))
    SSHBrowser.openInEdge(url("https://a.test"))
    SSHBrowser.openInEdge(url("file:///etc/passwd"))
    r.check("open in ego lite / Edge, web addresses only", launched == ["com.citrolabs.ego.lite https://a.test",
            "com.microsoft.edgemac https://a.test"], "\(launched)")
    prefs.openLinksIn = .system
    flag("dead", true)
    route = await browser.route(url("http://localhost:3000"), destination: d)
    r.check("no master, loopback: the host's page, not the Mac's localhost", route == .unshared(d), "\(route)")
    route = await browser.route(url("https://example.com"), destination: d)
    r.check("no master, another host: never this Mac's network quietly", route == .unshared(d), "\(route)")
    flag("dead", false)

    // MARK: forwards

    reset()
    var made = await browser.prepare(url("http://localhost:3000/x"), for: d)
    r.check("a loopback URL keeps its port", made == .load(url("http://localhost:3000/x")), "\(made)")
    var log = calls()
    r.check("control socket from ssh -G", log.count == 4 && log[1] == ["-G", "-o", "ControlPath=/tmp/ctl/%C", "-p", "2222", "--", "dev@box"],
            "\(log)")
    let control = ["-F", "none", "-S", "/tmp/bratty-fake/sock", "-O"]
    var proxyPort = ""
    if log.count == 4, log[2].count == 12 { proxyPort = String(log[2][9].dropFirst("127.0.0.1:".count)) }
    r.check("proxy: -O forward -D on loopback", log.count == 4 && log[2] == control + ["forward", "-o", "BatchMode=yes",
            "-D", "127.0.0.1:\(proxyPort)", "--", "dev@box"] && UInt16(proxyPort) != nil, "\(log)")
    r.check("loopback: -O forward -L, same port, both loopback addresses", log.count == 4 && log[3] == control + ["forward", "-o",
            "BatchMode=yes", "-L", "127.0.0.1:3000:localhost:3000", "-L", "[::1]:3000:localhost:3000", "--", "dev@box"], "\(log)")
    r.check("the store has a proxy without failover",
            SSHBrowser.dataStore(for: d).proxyConfigurations.map(\.allowFailover) == [false])
    reset()
    made = await browser.prepare(url("http://127.0.0.1:3000/y"), for: d)
    r.check("a second load forwards nothing again", calls().count == 1 && made == .load(url("http://127.0.0.1:3000/y")), "\(calls())")
    made = await browser.prepare(url("http://0.0.0.0:3000/z"), for: d)
    r.check("0.0.0.0 becomes localhost", made == .load(url("http://localhost:3000/z")), "\(made)")
    reset()
    made = await browser.prepare(url("http://intranet.test/a"), for: d)
    r.check("another host needs only the proxy", calls().count == 1 && made == .load(url("http://intranet.test/a")), "\(calls())")

    busy = [5000]
    reset()
    made = await browser.prepare(url("http://localhost:5000/"), for: d)
    var suggested: UInt16 = 0
    if case .busy(5000, let s) = made { suggested = s }
    r.check("a busy port is reported, with another one, and nothing is forwarded", suggested != 0 && suggested != 5000
            && !calls().contains { $0.contains("-L") }, "\(made) \(calls())")
    made = await browser.prepare(url("http://localhost:5000/p"), for: d, localPort: 5001)
    r.check("the other port: URL rewritten", made == .load(url("http://localhost:5001/p")), "\(made)")
    r.check("forwarded to the remote's own port", calls().contains { $0.contains("127.0.0.1:5001:localhost:5000") }, "\(calls())")
    made = await browser.prepare(url("http://localhost:5001/q"), for: d)
    r.check("a link to the local port stays", made == .load(url("http://localhost:5001/q")), "\(made)")

    foreign = [6000]
    reset()
    made = await browser.prepare(url("http://localhost:6000/"), for: d)
    if case .problem = made { r.check("a listener that isn't the master's is refused and cancelled",
                                      calls().contains { $0.contains("cancel") && $0.contains("127.0.0.1:6000:localhost:6000") }) }
    else { r.check("a listener that isn't the master's is refused", false, "\(made)") }
    foreign = []
    flag("refuse", true)
    made = await browser.prepare(url("http://localhost:7000/"), for: d)
    if case .problem(let why) = made { r.check("a refused forward is a problem", why.contains("AllowTcpForwarding"), why) }
    else { r.check("a refused forward is a problem", false, "\(made)") }
    flag("refuse", false)

    flag("dead", true)
    reset()
    made = await browser.prepare(url("http://localhost:3000/"), for: d)
    r.check("dead master: unshared, nothing forwarded", made == .unshared && calls().count == 1, "\(made) \(calls())")
    flag("dead", false)
    flag("pid", true, "4343")
    reset()
    _ = await browser.prepare(url("http://localhost:3000/"), for: d)
    r.check("a new master gets the forwards again", calls().contains { $0.contains("-D") } && calls().contains { $0.contains("-L") },
            "\(calls())")

    // MARK: data stores

    let id = SSHBrowser.dataStoreID(for: d)
    r.check("data store: stable per destination", id == SSHBrowser.dataStoreID(for: SSHDestination(destination: "dev@box", options: ["-p", "2222"]))
            && SSHBrowser.dataStore(for: d) === SSHBrowser.dataStore(for: d) && SSHBrowser.dataStore(for: d).identifier == id)
    r.check("data store: distinct across hosts and ports, never default", id != SSHBrowser.dataStoreID(for: other)
            && id != SSHBrowser.dataStoreID(for: SSHDestination(destination: "dev@box"))
            && SSHBrowser.dataStore(for: d) !== WKWebsiteDataStore.default())

    // MARK: tabs and lifetime

    let c = makeController()
    let pane = c.model.selected!.focusedPane!
    var tabs: [(tab: FakeTab, store: WKWebsiteDataStore?, badge: String?)] = []
    browser.openTab = { _, store, badge in
        let t = FakeTab()
        tabs.append((t, store, badge))
        return t
    }
    await browser.open(url("http://localhost:3000/"), in: pane, destination: d)
    await browser.open(url("http://intranet.test/"), in: pane, destination: d)
    r.check("a host tab: that host's store and badge", tabs.count == 2 && tabs[0].store === SSHBrowser.dataStore(for: d)
            && tabs[0].badge == "dev@box" && tabs[0].tab.loaded == [url("http://localhost:3000/")], "\(tabs.map(\.tab.loaded))")
    if tabs.count == 2 {
        var nav = await browser.navigate(url("https://login.microsoftonline.com/"), in: tabs[0].tab)
        r.check("a sign-in redirect inside a tab leaves bratty", nav == .external, "\(nav)")
        var wanted: [UInt16] = []
        browser.confirmForward = { port, _ in wanted.append(port); return false }
        reset()
        nav = await browser.navigate(url("http://localhost:3005/"), in: tabs[0].tab)
        _ = await browser.navigate(url("http://localhost:3005/"), in: tabs[0].tab)
        if case .problem = nav { r.check("a page's new port: asked once, refused, not forwarded",
                                         wanted == [3005] && !calls().contains { $0.contains("-L") }, "\(wanted) \(calls())") }
        else { r.check("a page's new port is refused", false, "\(nav)") }
        browser.confirmForward = { port, _ in wanted.append(port); return true }
        nav = await browser.navigate(url("http://localhost:3006/"), in: tabs[0].tab)
        r.check("a page's new port is forwarded after a yes", nav == .allow && wanted == [3005, 3006], "\(nav) \(wanted)")
        nav = await browser.navigate(url("http://localhost:3001/"), in: tabs[0].tab, trusted: true)
        r.check("a navigation to another loopback port is forwarded first", nav == .allow
                && calls().contains { $0.contains("127.0.0.1:3001:localhost:3001") }, "\(nav)")
        busy = [3002]
        var offered: [UInt16] = []
        browser.confirmPort = { port, _ in offered.append(port); return false }
        nav = await browser.navigate(url("http://localhost:3002/"), in: tabs[0].tab)
        if case .problem = nav { r.check("a declined port offer is an error page", offered == [3002]) }
        else { r.check("a declined port offer is an error page", false, "\(nav)") }
        reset()
        browser.tabClosed(tabs[0].tab)
        r.check("rules went into each tab before its load", !tabs[0].tab.rules.isEmpty && !tabs[1].tab.rules.isEmpty)
        await sleepMs(300)
        r.check("forwards stay while a tab of that host is open", !calls().contains { $0.contains("cancel") }, "\(calls())")
        browser.tabClosed(tabs[1].tab)
        // The new master has three -L (3000, 3001, 3006; 3002 and 3005 were declined) and the -D.
        _ = await waitFor { calls().filter { $0.contains("cancel") }.count == 4 }
        await sleepMs(300)
        let cancels = calls().filter { $0.contains("cancel") }
        r.check("the last tab cancels every forward", cancels.count == 4
                && [3000, 3001, 3006].allSatisfy { port in cancels.filter { $0.contains("127.0.0.1:\(port):localhost:\(port)") }.count == 1 }
                && cancels.filter { $0.contains("-D") }.count == 1, "\(cancels)")
    }
    await browser.open(url("http://localhost:3000/"), in: pane, destination: d)
    reset()
    browser.shutdown()
    r.check("quit cancels the forwards", calls().filter { $0.contains("cancel") }.count == 2, "\(calls())")
    flag("dead", true)
    tabs = []
    await browser.open(url("http://localhost:3000/"), in: pane, destination: d)
    r.check("dead master: a tab that offers to connect, nothing loaded", tabs.count == 1 && tabs[0].tab.loaded.isEmpty
            && tabs[0].tab.asked.count == 1 && tabs[0].store !== nil && system.isEmpty, "\(system)")
    flag("dead", false)

    let compile = browser.compileRules
    browser.compileRules = { _, _ in nil }
    browser.shutdown()
    let fresh = SSHBrowser(controlDirectory: "/tmp/ctl", environment: ["BRATTY_SSH_BIN": ssh])
    fresh.listenerIsOurs = { _, _ in true }
    fresh.portBusy = { _ in false }
    fresh.compileRules = { _, _ in nil }
    var unprotected: [FakeTab] = []
    fresh.openTab = { _, _, _ in unprotected.append(FakeTab()); return unprotected.last }
    fresh.pollInterval = .seconds(3600)
    await fresh.open(url("http://localhost:3000/"), in: pane, destination: d)
    r.check("no rules: the tab is refused and loads nothing", unprotected.first?.refused.isEmpty == false
            && unprotected.first?.loaded.isEmpty == true)
    fresh.shutdown()
    browser.compileRules = compile

    let saved = browser.preferences
    browser.preferences = { LinkPreferences(proxy: false) }
    let remote = await browser.route(url("http://intranet.test/"), destination: d)
    let local = await browser.route(url("http://localhost:3000/"), destination: d)
    r.check("proxy off: only loopback links use the host", remote == .system && local == .host(d), "\(remote) \(local)")
    reset()
    await browser.open(url("http://localhost:3000/"), in: pane, destination: d)
    r.check("proxy off: a forward and no -D", calls().contains { $0.contains("-L") } && !calls().contains { $0.contains("-D") },
            "\(calls())")
    browser.shutdown()
    browser.preferences = saved

    // MARK: terminal links (UntrustedURL first)

    c.sshArgumentsProvider = { _ in ["ssh", "-p", "2222", "dev@box"] }
    c.installLinkRouting(browser)
    tabs = []
    func click(_ s: String, from view: NSView?) {
        GhosttyRuntime.openTerminalURL(s, kind: GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN, window: nil, from: view)
    }
    click("http://localhost:3000/", from: pane.surface)
    _ = await waitFor { tabs.first?.tab.loaded.count == 1 }
    r.check("a link in an ssh pane opens a tab through the host", tabs.count == 1 && system.isEmpty, "\(tabs.count) \(system)")
    var asked: [UntrustedURLPrompt] = []
    UntrustedURLAlert.testHook = { asked.append($0); return false }
    click("http://localhost:3000/\u{202e}x", from: pane.surface)
    await sleepMs(200)
    r.check("UntrustedURL blocks before any routing", asked.count == 1 && tabs.count == 1, "\(asked) \(tabs.count)")
    UntrustedURLAlert.testHook = nil
    click("https://login.microsoftonline.com/", from: pane.surface)
    r.check("a work site from an ssh pane: the system browser", system == [url("https://login.microsoftonline.com/")]
            && tabs.count == 1, "\(system)")
    system = []
    c.sshArgumentsProvider = { _ in ["vim"] }
    click("https://example.com/", from: pane.surface)
    r.check("a local pane: the system browser by default", system == [url("https://example.com/")] && tabs.count == 1, "\(system)")
    system = []
    click("https://example.com/", from: nil)
    r.check("no source view: the system browser", system.count == 1)
    browser.shutdown()

    // MARK: the real checks

    let probe = Probe(socks: false)
    await sleepMs(300)
    r.check("a listening port is busy and is its process's", LocalPort.isBusy(probe.port)
            && LocalPort.isListening(pid: getpid(), port: probe.port) && !LocalPort.isListening(pid: getppid(), port: probe.port))
    let free = LocalPort.free() ?? 0
    r.check("a free port is not busy, and nobody's", free != 0 && !LocalPort.isBusy(free) && !LocalPort.isListening(pid: getpid(), port: free))

    // Spike: which loopback names reach a data store's SOCKS proxy. Informational: the -L forward
    // serves them either way; only the non-loopback name must go through the proxy.
    let proxy = Probe(socks: true)
    await sleepMs(300)
    let store = WKWebsiteDataStore.nonPersistent()
    var config = ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: proxy.port)!))
    config.allowFailover = false
    store.proxyConfigurations = [config]
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = store
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 200), configuration: configuration)
    for host in ["localhost", "127.0.0.1", "app.localhost", "nowhere.invalid"] {
        let p = proxy.seen.count, direct = probe.seen.count
        web.load(URLRequest(url: url("http://\(host):\(probe.port)/x"), timeoutInterval: 3))
        _ = await waitFor { proxy.seen.count > p || probe.seen.count > direct }
        await sleepMs(300)
        web.stopLoading()
        let viaProxy = proxy.seen.count > p
        print("SPIKE \(host): \(viaProxy ? "through the SOCKS proxy" : probe.seen.count > direct ? "direct, proxy bypassed" : "nothing arrived")")
        if host == "nowhere.invalid" {
            r.check("a non-loopback name goes through the proxy", viaProxy && probe.seen.count == direct, "\(proxy.seen)")
        }
    }

    await checkLoopbackBlock(r, pane: pane, ssh: ssh, flag: { flag($0, $1) })
    await checkUnshared(r, c: c, pane: pane, dir: dir, ssh: ssh, flag: { flag($0, $1) })

    print("\(r.passed) passed, \(r.failed) failed")
    return r.failed == 0 ? 0 : 1
}
