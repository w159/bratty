import AppKit
import CryptoKit
import BrattyTerminal
import Network
import WebKit

// Links from an ssh pane open in an Bratty browser tab that reaches the network through that host, over the
// pane's shared ssh connection (ControlMaster): `-O forward -D` as the tab's SOCKS proxy (no failover), and
// `-O forward -L` for loopback URLs. WebKit sends localhost and 127.0.0.1 straight to this Mac, past any
// proxy, so every host tab carries a content rule list that blocks loopback loads except to the local ports
// of this host's verified forwards. Only the user opens a forward; a page's navigation or a redirect to a new
// port asks first. WebRTC passes neither rules nor proxy, so host tabs have no peer connections (BrowserTab).
// Bratty opens its own ssh connection only when the user asks (SSHConnect.swift); a dead master means a dead
// proxy and no loopback port allowed. With the proxy setting off, non-loopback loads use this Mac's own network.
// Both listeners are on loopback without authentication: any local process can use them while they exist.

/// Where links that don't belong to an ssh host open (setting `openLinksIn`).
enum LinkTarget: String, CaseIterable { case bratty, system, edge, ego }

struct LinkPreferences {
    var openLinksIn: LinkTarget = .system
    /// An ssh pane's links open through its host (setting `sshLinksInBrowser`); off: `openLinksIn`.
    var sshLinks = true
    /// The user's own sites that never open in Bratty (setting `externalSites`), on top of the Microsoft ones.
    var externalSites: [String] = []
    /// A host tab's other addresses go through the host too (setting `sshBrowserProxy`); off: no -D.
    var proxy = true
}

enum LinkRoute: Equatable {
    case system, edge, ego
    /// An Bratty tab with no proxy.
    case tab
    /// An Bratty tab through this host.
    case host(SSHDestination)
    /// An Bratty tab of this host that offers to connect: it needs the host and no connection is shared.
    case unshared(SSHDestination)
}

/// What a browser tab does with a main-frame navigation.
enum SSHNavigation: Equatable {
    case allow, external
    case redirect(URL)
    case problem(String)
    case unshared
}

/// What a host tab loads once its forwards are there.
enum SSHPrepared: Equatable {
    case load(URL)
    /// Another program on this Mac has `port`; `suggested` is free.
    case busy(port: UInt16, suggested: UInt16)
    /// A page wants a port that is not forwarded: the user decides.
    case ask(UInt16)
    case problem(String)
    case unshared
}

@MainActor protocol SSHBrowserTab: AnyObject {
    func load(_ url: URL, trusted: Bool)
    /// Whether Reload on the problem or choices page loads on the user's authority.
    var failedTrusted: Bool { get set }
    func showProblem(_ reason: String, for url: URL)
    /// A page of the app's own in place of the site, with buttons.
    func showChoices(_ text: String, for url: URL?, _ choices: [LinkChoice])
    func clearProblem()
    /// Install these loopback rules in place of the earlier ones.
    func protect(_ rules: WKContentRuleList)
    /// No rules could be made: the tab loads nothing.
    func refuse(_ reason: String)
    func refreshBadge()
}

enum LinkRules {
    /// Microsoft sign-in and Microsoft 365: device compliance and SSO need a real browser.
    static let workSites = [
        "microsoftonline.com", "microsoftonline.us", "login.microsoft.com", "login.live.com", "login.windows.net",
        "microsoft365.com", "office.com", "office365.com", "sharepoint.com", "onedrive.com", "outlook.com",
        "cloud.microsoft", "teams.microsoft.com", "portal.azure.com", "entra.microsoft.com", "intune.microsoft.com",
        "admin.microsoft.com",
    ]

    static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

    private static func host(_ url: URL) -> String {
        var h = (url.host(percentEncoded: false) ?? "").lowercased()
        while h.hasSuffix(".") { h.removeLast() }
        return h
    }

    static func isWorkSite(_ url: URL, extra: [String] = []) -> Bool {
        let h = host(url)
        return (workSites + extra).contains { entry in
            // The user may type "*.example.com", "example.com:8443/login" or a whole URL.
            var s = entry.lowercased().trimmingCharacters(in: .whitespaces)
            if let typed = URL(string: s.contains("://") ? s : "https://" + s)?.host(percentEncoded: false) { s = typed }
            if s.hasPrefix("*.") { s.removeFirst(2) }
            while s.hasSuffix(".") { s.removeLast() }
            return !s.isEmpty && (h == s || h.hasSuffix("." + s))
        }
    }

    /// Every spelling of "this machine": localhost, 127/8 in any numeric form, 0.0.0.0, ::1, ::.
    static func isLoopback(_ url: URL) -> Bool {
        let h = host(url).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" || h.hasSuffix(".localhost") { return true }
        var v4 = in_addr()
        if inet_aton(h, &v4) != 0 {
            let a = UInt32(bigEndian: v4.s_addr)
            return a >> 24 == 127 || a == 0
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, h, &v6) == 1 else { return false }
        let b = withUnsafeBytes(of: &v6) { Array($0) }
        if b[0..<15].allSatisfy({ $0 == 0 }) { return b[15] <= 1 }
        return b[0..<10].allSatisfy { $0 == 0 } && b[10] == 0xff && b[11] == 0xff && b[12] == 127
    }

    static func port(_ url: URL) -> UInt16 {
        UInt16(exactly: url.port ?? (["https", "wss"].contains(url.scheme?.lowercased() ?? "") ? 443 : 80)) ?? 0
    }

    /// A WKContentRuleList: every loopback load blocked, except to the `allowed` local ports by the names
    /// a forward listens on. WebKit matches the canonical URL (numeric hosts are already dotted).
    static func loopbackRules(allowed: [UInt16]) -> String {
        let start = #"^[a-z]+://([^/?#]*@)?"#
        let blocked = [#"localhost\.?"#, #"[^/?#@:]*\.localhost\.?"#, #"127\.[0-9.]+"#, #"0\.[0-9.]+"#, #"\[::\]"#,
                       #"\[::1\]"#, #"\[::ffff:7f[0-9a-f][0-9a-f]:[0-9a-f]+\]"#, #"\[::ffff:0:0\]"#]
        let listening = [#"localhost"#, #"[^/?#@:]*\.localhost"#, #"127\.0\.0\.1"#, #"\[::1\]"#]
        func rule(_ filter: String, _ action: String) -> [String: [String: String]] {
            ["trigger": ["url-filter": filter], "action": ["type": action]]
        }
        var rules = blocked.map { rule(start + $0 + "[:/]", "block") }
        for port in Set(allowed).sorted() {
            for host in listening {
                rules.append(rule(start + host + ":\(port)/", "ignore-previous-rules"))
                // The default port is not written in a URL.
                if port == 80 { for s in ["http", "ws"] { rules.append(rule("^\(s)://([^/?#]*@)?\(host)/", "ignore-previous-rules")) } }
                if port == 443 { for s in ["https", "wss"] { rules.append(rule("^\(s)://([^/?#]*@)?\(host)/", "ignore-previous-rules")) } }
            }
        }
        let data = (try? JSONSerialization.data(withJSONObject: rules, options: .sortedKeys)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

/// Loopback ports on this Mac.
enum LocalPort {
    private static func address(_ family: Int32, _ port: UInt16) -> (sockaddr_storage, socklen_t) {
        var storage = sockaddr_storage()
        let size = family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size
        withUnsafeMutableBytes(of: &storage) { raw in
            if family == AF_INET {
                var a = sockaddr_in()
                a.sin_len = UInt8(size)
                a.sin_family = sa_family_t(AF_INET)
                a.sin_port = port.bigEndian
                a.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
                raw.storeBytes(of: a, as: sockaddr_in.self)
            } else {
                var a = sockaddr_in6()
                a.sin6_len = UInt8(size)
                a.sin6_family = sa_family_t(AF_INET6)
                a.sin6_port = port.bigEndian
                a.sin6_addr = in6addr_loopback
                raw.storeBytes(of: a, as: sockaddr_in6.self)
            }
        }
        return (storage, socklen_t(size))
    }

    /// Something answers on 127.0.0.1 or ::1 (wildcard listeners too, which a bind would not notice).
    static func isBusy(_ port: UInt16) -> Bool {
        [AF_INET, AF_INET6].contains { family in
            let fd = socket(family, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            var (storage, size) = address(family, port)
            return withUnsafePointer(to: &storage) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) == 0 }
            }
        }
    }

    /// A free port chosen by the system.
    static func free() -> UInt16? {
        for _ in 0..<8 {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var (storage, size) = address(AF_INET, 0)
            let port: UInt16? = withUnsafeMutablePointer(to: &storage) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) { a in
                    guard bind(fd, a, size) == 0, getsockname(fd, a, &size) == 0 else { return nil }
                    return a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
                }
            }
            if let port, !isBusy(port) { return port }
        }
        return nil
    }

    /// `pid` holds a listening TCP socket on `port` (libproc: the port really is that process's).
    static func isListening(pid: pid_t, port: UInt16) -> Bool {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return false }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 8)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard used > 0 else { return false }
        return fds.prefix(Int(used) / stride).contains { fd in
            guard fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return false }
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP),
                  info.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { return false }
            let local = info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport
            return UInt16(truncatingIfNeeded: local).byteSwapped == port
        }
    }
}

@MainActor final class SSHBrowser {
    static let shared = SSHBrowser()

    private struct Host {
        var master: pid_t = 0
        var socket = ""
        var proxy: UInt16?
        /// Remote port -> local port (the same unless the user took another).
        var forwards: [UInt16: UInt16] = [:]
        var tabs: [ObjectIdentifier: WeakTab] = [:]
        /// Remote ports the user asked for (forwarded again for a new master), and those they refused.
        var approved: Set<UInt16> = []
        var declined: Set<UInt16> = []
    }

    private struct WeakTab { weak var tab: (any SSHBrowserTab)? }

    let controlDirectory: String?
    let environment: [String: String]?
    /// The masters Bratty started (SSHConnect.swift).
    var owned: [SSHDestination: OwnedMaster] = [:]
    var connectTimeout = 15
    var connectDeadline: Duration = .seconds(30)
    var freePort: () -> UInt16? = { LocalPort.free() }
    private var hosts: [SSHDestination: Host] = [:]
    /// One ssh conversation per destination at a time.
    private var queue: [SSHDestination: Task<Void, Never>] = [:]
    private var compiled: [String: WKContentRuleList] = [:]
    /// Asks the master whether it lives, only while a host tab is open.
    private var poller: Task<Void, Never>?
    var pollInterval: Duration = .seconds(2)
    var compileRules: (String, String) async -> WKContentRuleList? = { id, json in
        try? await WKContentRuleListStore.default()?.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json)
    }
    /// A page wants the host's port: forward it?
    var confirmForward: (UInt16, String) -> Bool = { port, host in
        guard !GhosttyRuntime.headless else { return false }
        let alert = NSAlert()
        alert.messageText = "Forward port \(port) from \(host)?"
        alert.informativeText = "A web page asked for localhost port \(port). Forwarding lets this tab, and other programs "
            + "on this Mac, reach the service on that port of \(host)."
        alert.addButton(withTitle: "Don't Forward")
        alert.addButton(withTitle: "Forward")
        return alert.runModal() == .alertSecondButtonReturn
    }

    // The lead wires these; tests replace them.
    var preferences: () -> LinkPreferences = { LinkPreferences() }
    /// A new browser tab next to `pane` with this data store (nil: the default one) and "via" badge.
    var openTab: (Pane, WKWebsiteDataStore?, String?) -> (any SSHBrowserTab)? = { _, _, _ in nil }
    var listenerIsOurs: (pid_t, UInt16) -> Bool = { LocalPort.isListening(pid: $0, port: $1) }
    var portBusy: (UInt16) -> Bool = { LocalPort.isBusy($0) }
    /// Port `busy` is taken on this Mac: use `other` instead?
    var confirmPort: (UInt16, UInt16) -> Bool = { busy, other in
        guard !GhosttyRuntime.headless else { return false }
        let alert = NSAlert()
        alert.messageText = "Port \(busy) is in use on this Mac"
        alert.informativeText = "Another program has it. Forward the host's port \(busy) to local port \(other) instead? "
            + "The page's address changes, so its cookies and origin checks may not match."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Use Port \(other)")
        return alert.runModal() == .alertSecondButtonReturn
    }

    init(controlDirectory: String? = BrattyPaths().sshControlDirectory(), environment: [String: String]? = nil) {
        self.controlDirectory = controlDirectory
        self.environment = environment
    }

    // MARK: Routing

    func route(_ url: URL, destination: SSHDestination?) async -> LinkRoute {
        guard LinkRules.isWeb(url) else { return .system }
        if isWorkSite(url) { return external }
        if let destination, throughHost(url) {
            // Never this Mac's network instead: the host's localhost and names mean something else here.
            return await master(destination) != nil ? .host(destination) : .unshared(destination)
        }
        return preferred
    }

    func isShared(_ d: SSHDestination) async -> Bool { await master(d) != nil }

    /// What explain() asks a live host: its master's socket and the forwards (remote port -> local).
    func route(of d: SSHDestination) -> (socket: String, forwards: [UInt16: UInt16])? {
        guard let host = hosts[d], host.master != 0, !host.socket.isEmpty else { return nil }
        return (host.socket, host.forwards)
    }

    /// "Open on This Mac": the user chose this Mac's network.
    func openOnThisMac(_ url: URL) {
        switch preferred {
        case .edge: Self.openInEdge(url)
        case .ego: Self.openInEgoLite(url)
        default: GhosttyRuntime.openURL(url)
        }
    }

    /// The globe button and New Browser Tab in an ssh pane: a blank tab of the host.
    func openBlank(in pane: Pane, destination d: SSHDestination) -> (any SSHBrowserTab)? {
        guard let tab = openTab(pane, Self.dataStore(for: d), d.displayName) else { return nil }
        tabOpened(tab, d)
        Task { [self, weak tab, weak pane] in
            guard let tab, await adopt(tab, d), await master(d) == nil, destination(of: tab) == d else { return }
            offerConnect(tab, d, nil) { [weak self, weak pane] in
                if let pane { _ = self?.openTab(pane, nil, nil) }
            }
        }
        return tab
    }

    /// The first load of `url` in `tab`, a tab of `d`.
    func show(_ url: URL, in tab: any SSHBrowserTab, _ d: SSHDestination, trusted: Bool = true) async {
        switch await navigation(url, to: d, trusted: trusted) {
        case .allow: tab.load(url, trusted: trusted)
        case .redirect(let other): tab.load(other, trusted: trusted)
        case .problem(let why):
            tab.showProblem(why, for: url)
            tab.failedTrusted = trusted
        case .unshared: offerConnect(tab, d, url, trusted: trusted)
        case .external: openExternally(url)
        }
    }

    private func throughHost(_ url: URL) -> Bool {
        let p = preferences()
        return p.sshLinks && (p.proxy || LinkRules.isLoopback(url))
    }

    private func isWorkSite(_ url: URL) -> Bool { LinkRules.isWorkSite(url, extra: preferences().externalSites) }

    /// The browser for sites that never open in Bratty. Not ego lite: agents drive it.
    private var external: LinkRoute {
        preferences().openLinksIn == .edge && Self.isInstalled(Self.edgeID) ? .edge : .system
    }

    private var preferred: LinkRoute {
        switch preferences().openLinksIn {
        case .bratty: .tab
        case .edge: Self.isInstalled(Self.edgeID) ? .edge : .system
        case .ego: Self.isInstalled(Self.egoLiteID) ? .ego : .system
        case .system: .system
        }
    }

    /// A link clicked in `pane`. false: not handled, the caller opens it in the system browser.
    func handle(_ url: URL, in pane: Pane, destination: SSHDestination?) -> Bool {
        guard LinkRules.isWeb(url) else { return false }
        // Nothing to ask ssh: decide now.
        if destination == nil || isWorkSite(url) || !throughHost(url) {
            let route = isWorkSite(url) ? external : preferred
            if route == .system { return false }
            follow(route, url, pane)
            return true
        }
        Task { await open(url, in: pane, destination: destination) }
        return true
    }

    /// A link clicked while a tmux client runs in `pane`: ask tmux first, off the main thread.
    func handle(_ url: URL, in pane: Pane, tmuxClient client: pid_t, tmux: String?, directories: [String]) -> Bool {
        guard LinkRules.isWeb(url), !isWorkSite(url), throughHost(url) else { return handle(url, in: pane, destination: nil) }
        Task {
            let answer = await Task.detached(priority: .userInitiated) {
                TmuxSSH.resolve(client: client, tmux: tmux, directories: directories)
            }.value
            switch answer {
            case .ssh(let d): await open(url, in: pane, destination: d)
            case .local: if !handle(url, in: pane, destination: nil) { GhosttyRuntime.openURL(url) }
            case .unknown: explainTmux(url, in: pane)
            }
        }
        return true
    }

    private func explainTmux(_ url: URL, in pane: Pane) {
        guard let tab = openTab(pane, nil, nil) else { return }
        let loopback = LinkRules.isLoopback(url)
        let choices = loopback ? [] : [LinkChoice(title: "Open on This Mac") { [weak self] in self?.openOnThisMac(url) }]
        // No address for the page: a reload would load the link on this Mac's network.
        tab.showChoices("ssh is running inside tmux, and Bratty could not tell which tmux pane this link came from, "
            + "so it was not opened.\n\n\(url.absoluteString)\n\nIf it belongs to an ssh session, run that ssh in a "
            + "Bratty pane outside tmux and open the link there.", for: nil, choices)
    }

    func open(_ url: URL, in pane: Pane, destination: SSHDestination?) async {
        let route = await route(url, destination: destination)
        let d: SSHDestination, shared: Bool
        switch route {
        case .host(let host): (d, shared) = (host, true)
        // The page is a tab of the host's own store, which only has a dead proxy.
        case .unshared(let host): (d, shared) = (host, false)
        default: return follow(route, url, pane)
        }
        guard let tab = openTab(pane, Self.dataStore(for: d), d.displayName) else { return }
        tabOpened(tab, d)
        guard await adopt(tab, d) else { return }
        if shared { await show(url, in: tab, d) } else { offerConnect(tab, d, url) }
    }

    private func follow(_ route: LinkRoute, _ url: URL, _ pane: Pane) {
        switch route {
        case .edge: Self.openInEdge(url)
        case .ego: Self.openInEgoLite(url)
        case .tab: openTab(pane, nil, nil)?.load(url, trusted: true)
        case .system, .host, .unshared: GhosttyRuntime.openURL(url)
        }
    }

    // MARK: Tabs

    func tabOpened(_ tab: any SSHBrowserTab, _ d: SSHDestination) {
        hosts[d, default: Host()].tabs[ObjectIdentifier(tab)] = WeakTab(tab: tab)
        watch()
    }

    /// The rules go in before the first load. false: none could be made, the tab is refused.
    func adopt(_ tab: any SSHBrowserTab, _ d: SSHDestination) async -> Bool {
        await serialized(d) { await self.applyRules(d) }
    }

    @discardableResult
    private func applyRules(_ d: SSHDestination) async -> Bool {
        guard let host = hosts[d] else { return true }
        let allowed = host.master == 0 ? [] : host.forwards.values.filter { listenerIsOurs(host.master, $0) }
        let json = LinkRules.loopbackRules(allowed: allowed)
        var list = compiled[json]
        if list == nil {
            let digest = SHA256.hash(data: Data(json.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
            list = await compileRules("bratty-loopback-" + digest, json)
            compiled[json] = list
        }
        for entry in (hosts[d]?.tabs ?? [:]).values {
            if let list { entry.tab?.protect(list) }
            else { entry.tab?.refuse("Bratty could not set up the block on this Mac's localhost, so this host tab loads nothing.") }
        }
        return list != nil
    }

    /// The master is gone: its forwards with it, so no loopback port is ours and nothing may leave.
    private func lost(_ d: SSHDestination) {
        guard var host = hosts[d] else { return }
        host.master = 0
        host.socket = ""
        host.proxy = nil
        host.forwards = [:]
        hosts[d] = host
        if preferences().proxy { Self.dataStore(for: d).proxyConfigurations = [Self.deadProxy] }
    }

    private func watch() {
        guard poller == nil else { return }
        poller = Task { [weak self] in
            while let self, hosts.values.contains(where: { !$0.tabs.isEmpty }) {
                try? await Task.sleep(for: pollInterval)
                for d in Array(hosts.keys) { await serialized(d) { await self.verify(d) } }
            }
            self?.poller = nil
        }
    }

    private func verify(_ d: SSHDestination) async {
        guard let host = hosts[d], host.master != 0, !host.tabs.isEmpty else { return }
        if await master(d)?.pid != host.master {
            lost(d)
        } else {
            let stale = host.forwards.filter { !listenerIsOurs(host.master, $0.value) }.map(\.key)
            let proxyGone = host.proxy.map { !listenerIsOurs(host.master, $0) } ?? false
            guard !stale.isEmpty || proxyGone else { return }
            for remote in stale { hosts[d]?.forwards[remote] = nil }
            if proxyGone {
                hosts[d]?.proxy = nil
                Self.dataStore(for: d).proxyConfigurations = [Self.deadProxy]
            }
        }
        await applyRules(d)
    }

    /// The host this tab goes through, nil: an ordinary tab.
    func destination(of tab: AnyObject) -> SSHDestination? {
        let id = ObjectIdentifier(tab)
        return hosts.first { $0.value.tabs[id] != nil }?.key
    }

    func tabClosed(_ tab: AnyObject) {
        guard let d = destination(of: tab) else { return }
        hosts[d]?.tabs[ObjectIdentifier(tab)] = nil
        guard hosts[d]?.tabs.isEmpty == true else { return }
        Task {
            await serialized(d) {
                // A new tab may have come in while this waited.
                guard let host = self.hosts[d], host.tabs.isEmpty else { return }
                self.hosts[d] = nil
                Self.dataStore(for: d).proxyConfigurations = [Self.deadProxy]
                for arguments in Self.cancellations(host, d) { _ = await self.ssh(arguments) }
                self.stopMaster(d)
            }
        }
    }

    /// Whether a main-frame navigation of this tab has to wait for `navigate`.
    func mustCheck(_ url: URL, in tab: AnyObject) -> Bool {
        LinkRules.isWeb(url) && (isWorkSite(url) || destination(of: tab) != nil)
    }

    /// The proxy setting changed. Off: every -D is cancelled at once. On: nothing goes out of a host
    /// tab until its next load has the proxy again.
    func proxySettingChanged() {
        let on = preferences().proxy
        for entry in hosts.values.flatMap(\.tabs.values) { entry.tab?.refreshBadge() }
        for d in hosts.keys {
            // At once, not behind what is queued: until then the tab would use this Mac's network.
            if on, hosts[d]?.proxy == nil { Self.dataStore(for: d).proxyConfigurations = [Self.deadProxy] }
            Task {
                await serialized(d) {
                    guard var host = self.hosts[d] else { return }
                    let store = Self.dataStore(for: d)
                    // The setting as it is now: it may have changed again while this waited.
                    if self.preferences().proxy {
                        if host.proxy == nil { store.proxyConfigurations = [Self.deadProxy] }
                        return
                    }
                    store.proxyConfigurations = []
                    guard let port = host.proxy else { return }
                    host.proxy = nil
                    self.hosts[d] = host
                    _ = await self.control("cancel", ["-D", "127.0.0.1:\(port)"], host.socket, d)
                }
            }
        }
    }

    /// Every main-frame navigation of an Bratty tab (links, redirects, the address field, reload).
    /// `trusted`: the user asked (typed, clicked in the terminal). A page or a redirect never is.
    func navigate(_ url: URL, in tab: AnyObject, trusted: Bool = false) async -> SSHNavigation {
        guard LinkRules.isWeb(url) else { return .allow }
        if isWorkSite(url) { return .external }
        guard let d = destination(of: tab) else { return .allow }
        if !preferences().proxy, !LinkRules.isLoopback(url) { return .allow }
        return await navigation(url, to: d, trusted: trusted)
    }

    /// Open a work site from a tab's navigation (`.external`).
    func openExternally(_ url: URL) {
        if external == .edge { Self.openInEdge(url) } else { GhosttyRuntime.openURL(url) }
    }

    private func navigation(_ url: URL, to d: SSHDestination, trusted: Bool) async -> SSHNavigation {
        if trusted { hosts[d]?.declined = [] }
        var prepared = await prepare(url, for: d, trusted: trusted)
        if case .ask(let port) = prepared {
            guard hosts[d]?.declined.contains(port) != true, confirmForward(port, d.displayName) else {
                hosts[d]?.declined.insert(port)
                return .problem("Port \(port) of \(d.displayName) is not forwarded. To open it, type the address.")
            }
            prepared = await prepare(url, for: d)
        }
        if case .busy(let port, let other) = prepared {
            guard confirmPort(port, other) else {
                return .problem("Port \(port) is in use on this Mac, so it can't be forwarded from \(d.displayName).")
            }
            prepared = await prepare(url, for: d, localPort: other)
        }
        switch prepared {
        case .load(let target): return target == url ? .allow : .redirect(target)
        case .problem(let why): return .problem(why)
        case .unshared: return .unshared
        case .busy(let port, _): return .problem("Port \(port) is in use on this Mac.")
        case .ask(let port): return .problem("Port \(port) is not forwarded.")
        }
    }

    // MARK: Forwards

    /// Make sure the connection, the proxy and (loopback) the port forward are there.
    func prepare(_ url: URL, for d: SSHDestination, localPort: UInt16? = nil, trusted: Bool = true) async -> SSHPrepared {
        await serialized(d) {
            let prepared = await self.forward(url, d, localPort, trusted)
            guard await self.applyRules(d) else { return .problem("The localhost block could not be set up.") }
            return prepared
        }
    }

    func serialized<T: Sendable>(_ d: SSHDestination, _ work: @escaping @MainActor () async -> T) async -> T {
        let previous = queue[d]
        let task = Task { @MainActor in
            await previous?.value
            return await work()
        }
        queue[d] = Task { _ = await task.value }
        return await task.value
    }

    private func forward(_ url: URL, _ d: SSHDestination, _ chosen: UInt16?, _ trusted: Bool) async -> SSHPrepared {
        guard let found = await master(d) else {
            lost(d)
            return .unshared
        }
        let pid = found.pid
        var host = hosts[d] ?? Host()
        // A new master knows nothing of the old one's forwards.
        if host.master != pid { host = Host(master: pid, tabs: host.tabs, approved: host.approved, declined: host.declined) }
        defer {
            // Tabs may have opened or closed during the awaits above and below.
            host.tabs = hosts[d]?.tabs ?? [:]
            host.declined = hosts[d]?.declined ?? []
            hosts[d] = host
        }
        if host.socket.isEmpty {
            var path = found.socket
            if path == nil { path = await controlSocket(d) }
            guard let path else { return .problem("ssh did not report its control socket.") }
            host.socket = path
        }

        if !preferences().proxy {
            // Only loopback uses the host; the rest of the tab is the Mac's own network.
            Self.dataStore(for: d).proxyConfigurations = []
        } else if host.proxy.map({ listenerIsOurs(pid, $0) }) != true {
            let store = Self.dataStore(for: d)
            store.proxyConfigurations = [Self.deadProxy]
            host.proxy = nil
            guard let port = freePort() else { return .problem("No free local port for the proxy.") }
            let spec = ["-D", "127.0.0.1:\(port)"]
            if let why = await control("forward", spec, host.socket, d) { return .problem(why) }
            guard listenerIsOurs(pid, port) else {
                _ = await control("cancel", spec, host.socket, d)
                return .problem("Could not confirm that the proxy port belongs to the SSH connection.")
            }
            host.proxy = port
            store.proxyConfigurations = [Self.proxy(port)]
        }

        guard LinkRules.isLoopback(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .load(url)
        }
        let asked = UInt16(exactly: url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)) ?? 0
        guard asked != 0 else { return .problem("The address has no usable port.") }
        // Already a forwarded local port (a redirected page linking to itself), else the remote port.
        let remote = host.forwards[asked] != nil ? asked : host.forwards.first { $0.value == asked }?.key ?? asked
        var local = host.forwards[remote]
        if let have = local, !listenerIsOurs(pid, have) {
            host.forwards[remote] = nil
            local = nil
        }
        if local == nil {
            guard trusted || host.approved.contains(remote) else { return .ask(remote) }
            let port = chosen ?? remote
            if portBusy(port) {
                guard let other = LocalPort.free() else { return .problem("Port \(port) is in use on this Mac.") }
                return .busy(port: port, suggested: other)
            }
            let spec = Self.loopbackForward(local: port, remote: remote)
            if let why = await control("forward", spec, host.socket, d) { return .problem(why) }
            guard listenerIsOurs(pid, port) else {
                _ = await control("cancel", spec, host.socket, d)
                return .problem("Could not confirm that port \(port) belongs to the SSH connection.")
            }
            host.forwards[remote] = port
            host.approved.insert(remote)
            local = port
        }
        guard let local else { return .load(url) }
        // Spellings the forward does not listen on (0.0.0.0, 127.0.0.2, ::) become localhost.
        let name = (parts.host ?? "").lowercased()
        let listening = name == "localhost" || name.hasSuffix(".localhost") || name == "127.0.0.1" || name == "[::1]" || name == "::1"
        if local == asked, listening { return .load(url) }
        if !listening { parts.host = "localhost" }
        if local != asked { parts.port = Int(local) }
        return .load(parts.url ?? url)
    }

    /// Both loopback addresses: "localhost" must not reach another program on ::1.
    private static func loopbackForward(local: UInt16, remote: UInt16) -> [String] {
        ["-L", "127.0.0.1:\(local):localhost:\(remote)", "-L", "[::1]:\(local):localhost:\(remote)"]
    }

    private static func cancellations(_ host: Host, _ d: SSHDestination) -> [[String]] {
        var specs = host.forwards.sorted { $0.key < $1.key }.map { loopbackForward(local: $0.value, remote: $0.key) }
        if let proxy = host.proxy { specs.append(["-D", "127.0.0.1:\(proxy)"]) }
        return specs.map { controlArguments("cancel", $0, host.socket, d) }
    }

    /// Quit: cancel every forward, waiting at most two seconds for each.
    func shutdown() {
        let tool = SSHProcess.tool("BRATTY_SSH_BIN", "/usr/bin/ssh", environment)
        for (d, host) in hosts {
            for arguments in Self.cancellations(host, d) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: tool)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                let done = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in done.signal() }
                if (try? process.run()) != nil, done.wait(timeout: .now() + 2) == .timedOut { process.terminate() }
            }
        }
        hosts = [:]
        stopAllMasters()
    }

    // MARK: ssh

    func ssh(_ arguments: [String]) async -> SSHProcess.Output? {
        try? await SSHProcess.run(SSHProcess.tool("BRATTY_SSH_BIN", "/usr/bin/ssh", environment), arguments)
    }

    /// The pid of the live shared master (`ssh -O check`).
    /// The pane's own master first (socket nil: `ssh -G` says where), else the one Bratty started.
    func master(_ d: SSHDestination) async -> (pid: pid_t, socket: String?)? {
        guard let dir = controlDirectory else { return nil }
        if let pid = await check(d, socket: "\(dir)/%C") { return (pid, nil) }
        guard let own = owned[d], own.process.isRunning, let pid = await check(d, socket: own.socket) else { return nil }
        return (pid, own.socket)
    }

    func check(_ d: SSHDestination, socket: String) async -> pid_t? {
        let result = await ssh(["-O", "check", "-o", "ControlPath=\(socket)", "-o", "BatchMode=yes"] + d.options + ["--", d.destination])
        guard let result, result.status == 0,
              let found = (result.err + result.out).firstMatch(of: #/pid=([0-9]+)/#) else { return nil }
        return pid_t(found.1)
    }

    /// The expanded ControlPath (`ssh -G`, which connects nowhere).
    private func controlSocket(_ d: SSHDestination) async -> String? {
        guard let dir = controlDirectory else { return nil }
        let result = await ssh(["-G", "-o", "ControlPath=\(dir)/%C"] + d.options + ["--", d.destination])
        guard let result, result.status == 0,
              let line = result.out.split(separator: "\n").first(where: { $0.hasPrefix("controlpath ") }) else { return nil }
        let path = String(line.dropFirst("controlpath ".count))
        return path.contains("%") ? nil : path
    }

    /// `-F none` and the socket itself: `-O forward` / `cancel` send every forward ssh knows of, and the
    /// user's configured ones must not be requested again or cancelled with ours.
    private static func controlArguments(_ operation: String, _ spec: [String], _ socket: String, _ d: SSHDestination) -> [String] {
        ["-F", "none", "-S", socket, "-O", operation, "-o", "BatchMode=yes"] + spec + ["--", d.destination]
    }

    /// nil: done. Else what to show.
    private func control(_ operation: String, _ spec: [String], _ socket: String, _ d: SSHDestination) async -> String? {
        let result = await ssh(Self.controlArguments(operation, spec, socket, d))
        if result?.status == 0 { return nil }
        let detail = result?.err.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "\(d.displayName) refused the port forward (AllowTcpForwarding may be off)."
            + (detail.isEmpty ? "" : "\n" + String(detail.prefix(300)))
    }

    // MARK: Data stores

    /// The same id for the same destination across launches, so each host has its own cookies.
    static func dataStoreID(for d: SSHDestination) -> UUID {
        let key = (["bratty-ssh", d.destination] + d.options).joined(separator: "\0")
        var b = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        b[6] = b[6] & 0x0f | 0x80
        b[8] = b[8] & 0x3f | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private static var stores: [UUID: WKWebsiteDataStore] = [:]

    /// A host's store. It starts with a proxy nothing listens on: without forwards nothing gets out.
    static func dataStore(for d: SSHDestination) -> WKWebsiteDataStore {
        let id = dataStoreID(for: d)
        if let store = stores[id] { return store }
        let store = WKWebsiteDataStore(forIdentifier: id)
        store.proxyConfigurations = [deadProxy]
        stores[id] = store
        return store
    }

    private static func proxy(_ port: UInt16) -> ProxyConfiguration {
        var p = ProxyConfiguration(socksv5Proxy: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!))
        p.allowFailover = false
        return p
    }

    private static var deadProxy: ProxyConfiguration { proxy(9) }

    /// Clear Browsing Data: the default store and every host's.
    static func clearAllData(completion: @escaping @MainActor () -> Void = {}) {
        WKWebsiteDataStore.fetchAllDataStoreIdentifiers { ids in
            MainActor.assumeIsolated {
                let all = [WKWebsiteDataStore.default()] + Set(ids).union(stores.keys).map {
                    stores[$0] ?? WKWebsiteDataStore(forIdentifier: $0)
                }
                var left = all.count
                for store in all {
                    store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
                        MainActor.assumeIsolated {
                            left -= 1
                            if left == 0 { completion() }
                        }
                    }
                }
            }
        }
    }

    // MARK: Other browsers

    static let egoLiteID = "com.citrolabs.ego.lite"
    static let edgeID = "com.microsoft.edgemac"
    static var applicationURL: (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    static var launch: (URL, URL) -> Void = { url, app in
        guard !GhosttyRuntime.headless else { return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Menu items are hidden when false.
    static func isInstalled(_ bundleID: String) -> Bool { applicationURL(bundleID) != nil }

    @discardableResult
    static func openInEgoLite(_ url: URL) -> Bool { open(url, with: egoLiteID) }

    @discardableResult
    static func openInEdge(_ url: URL) -> Bool { open(url, with: edgeID) }

    private static func open(_ url: URL, with bundleID: String) -> Bool {
        guard LinkRules.isWeb(url), let app = applicationURL(bundleID) else { return false }
        launch(url, app)
        return true
    }
}

extension BrattyController {
    /// Call once at startup: terminal links are routed by the pane they were clicked in.
    func installLinkRouting(_ browser: SSHBrowser? = nil) {
        // The app's own call, after it knows it is the only instance on this state directory.
        if browser == nil { Task { await SSHBrowser.shared.endLeftoverMasters() } }
        let browser = browser ?? .shared
        linkBrowser = browser
        GhosttyRuntime.linkRouter = { [weak self] url, view in
            guard let self, let pane = model.workspaces.flatMap(\.panes).first(where: { $0.surface === view })
            else { return false }
            let destination = linkDestination(for: pane)
            if destination == nil, pane.content == nil, sshArgumentsProvider == nil,
               let client = TmuxSSH.client(foregroundPID: pane.surface.foregroundPID) {
                return browser.handle(url, in: pane, tmuxClient: client, tmux: tmux.tmux, directories: tmux.directories)
            }
            return browser.handle(url, in: pane, destination: destination)
        }
    }
}
