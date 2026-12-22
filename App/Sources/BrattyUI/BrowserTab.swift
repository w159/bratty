import AppKit
import BrattyTokens
import WebKit

// A browser tab: a content tab (see ContentTab.swift) hosting a WKWebView. No bridge, no injected
// scripts (a host tab has a content rule list, see SSHBrowser.swift), no downloads; http, https, about and data only in the main frame. The default website
// data store persists sign-ins. Nothing WebKit exists until the first tab opens.

/// What the address field's text means.
enum BrowserAddress {
    /// Schemes written without "//". Anything else before a colon is a host ("localhost:3000").
    private static let opaque: Set<String> = ["about", "data", "mailto", "tel", "javascript", "file"]

    /// `internalNames` (a host tab): "intranet/wiki" is the server's host, not a search.
    static func url(for input: String, internalNames: Bool = false) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if internalNames, text.range(of: #"^[A-Za-z0-9\-_]+/\S*$"#, options: .regularExpression) != nil {
            return URL(string: "http://" + text) ?? search(text)
        }
        let colon = text.firstIndex(of: ":")
        let scheme = colon.map { String(text[..<$0]).lowercased() }
        if text.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*://"#, options: .regularExpression) != nil
            || scheme.map(opaque.contains) == true {
            return URL(string: text) ?? search(text)
        }
        if !text.contains(where: \.isWhitespace), let host = host(of: text),
           let url = URL(string: (isLocal(host) ? "http://" : "https://") + text) {
            return url
        }
        return search(text)
    }

    private static func search(_ text: String) -> URL? {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: plain).flatMap { URL(string: "https://duckduckgo.com/?q=" + $0) }
    }

    /// The host, if `text` (no scheme) looks like one with an optional port and path.
    private static func host(of text: String) -> String? {
        let authority = String(text.prefix { !"/?#".contains($0) })
        if authority.hasPrefix("[") { return authority.firstIndex(of: "]").map { String(authority[...$0]) } }
        let parts = authority.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 2, let host = parts.first,
              host.range(of: #"^[\p{L}\p{N}\-]+(\.[\p{L}\p{N}\-]+)*\.?$"#, options: .regularExpression) != nil else { return nil }
        let hasPort = parts.count == 2
        if hasPort, UInt16(parts[1]) == nil { return nil }
        if hasPort || host.lowercased() == "localhost" || ipv4(host) != nil { return host }
        // A domain: a dot and a last label that isn't a number ("3.14" is a search).
        return host.range(of: #"\.\p{L}[\p{L}\p{N}\-]+\.?$"#, options: .regularExpression) != nil ? host : nil
    }

    private static func ipv4(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        let bytes = parts.compactMap { UInt8($0) }
        return parts.count == 4 && bytes.count == 4 ? bytes : nil
    }

    /// Loopback and private hosts default to plain http (dev servers).
    private static func isLocal(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h.hasSuffix(".localhost") || h == "[::1]" { return true }
        guard let b = ipv4(h) else { return false }
        return b[0] == 127 || b[0] == 10 || b == [0, 0, 0, 0] || (b[0] == 192 && b[1] == 168)
            || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 169 && b[1] == 254)
    }
}

/// What to do with a navigation.
enum BrowserPolicy: Equatable {
    case allow, external, cancel

    /// `fromPage`: web content asked (a link or script), not the app.
    static func decide(_ url: URL, mainFrame: Bool, linkClicked: Bool, fromPage: Bool = false) -> BrowserPolicy {
        switch url.scheme?.lowercased() {
        case "http", "https": .allow
        case "data": mainFrame && fromPage ? .cancel : .allow
        case "about": mainFrame || ["about:blank", "about:srcdoc"].contains(url.absoluteString.prefix { !"?#".contains($0) })
            ? .allow : .cancel
        case "blob": mainFrame ? .cancel : .allow
        case "mailto", "tel": linkClicked ? .external : .cancel
        default: .cancel
        }
    }
}

/// Notes real mouse and key input: a page can fake a link click, not this.
final class GestureWebView: WKWebView {
    private var gesture: ContinuousClock.Instant?
    override func mouseDown(with event: NSEvent) {
        gesture = .now
        super.mouseDown(with: event)
    }
    override func keyDown(with event: NSEvent) {
        gesture = .now
        super.keyDown(with: event)
    }
    /// One action per input.
    func takeGesture() -> Bool {
        defer { gesture = nil }
        return gesture.map { .now - $0 < .seconds(2) } ?? false
    }
}

@MainActor final class BrowserTab: NSObject, PaneContent, WKNavigationDelegate, WKUIDelegate, NSTextFieldDelegate {
    // Seams: the tests answer these.
    static var confirmClear: () -> Bool = {
        let alert = NSAlert()
        alert.messageText = "Clear all browsing data?"
        alert.informativeText = "Cookies, sign-ins, caches and site storage of every browser tab are removed."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Clear")
        alert.alertStyle = .warning
        return alert.runModal() == .alertSecondButtonReturn
    }
    static var extensions = WebExtensions.shared
    var openExternal: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Web views ever made (the tests check none exists before the first tab).
    private(set) static var webViewsMade = 0

    private(set) var webView: WKWebView?
    let browserView = BrowserView()
    var onChange: () -> Void = {}
    /// The load the error page is about.
    private(set) var failedURL: URL?
    private var observers: [NSKeyValueObservation] = []
    /// The data: URL the app itself is loading: the only new data: page the top level may show.
    private var appData: URL?
    private let ssh: SSHBrowser
    private let via: String?
    /// The web address the user (typed, terminal link, Reload) is loading.
    private var appLoad: URL?
    var failedTrusted = false
    /// A work site was already opened outside without a user's input.
    private var openedByPage = false
    private var rules: WKContentRuleList?
    /// The workspace the tab is in, for the start page's recent pages and servers.
    var workspaceKey = ""
    var workspaceFolders: [String] = []
    private var refused: String?

    /// A host's tab brings that host's data store and the "via" badge.
    init(dataStore: WKWebsiteDataStore? = nil, via: String? = nil, ssh: SSHBrowser? = nil) {
        self.ssh = ssh ?? .shared
        self.via = via
        super.init()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore ?? .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        // A host tab: WebRTC passes neither the content rules nor the proxy, so it could reach this Mac's ports.
        // Private preference (no public one); --browser-ssh fails if WebKit drops it.
        if via != nil, configuration.preferences.responds(to: NSSelectorFromString("_setPeerConnectionEnabled:")) {
            configuration.preferences.setValue(false, forKey: "peerConnectionEnabled")
        }
        // Never on a host tab: an extension's own requests leave from this Mac.
        if via == nil { Self.extensions.attach(to: configuration) }
        let web: WKWebView = GestureWebView(frame: .zero, configuration: configuration)
        // A force-click preview of a host's link would load outside the proxy and the rules.
        if via != nil { web.allowsLinkPreview = false }
        Self.webViewsMade += 1
        web.navigationDelegate = self
        web.uiDelegate = self
        webView = web
        browserView.install(web)
        browserView.start.open = { [weak self] in self?.load($0) }
        browserView.via = via
        browserView.more.target = self
        browserView.more.action = #selector(showPageMenu)
        browserView.back.target = self
        browserView.back.action = #selector(goBack)
        browserView.forward.target = self
        browserView.forward.action = #selector(goForward)
        browserView.reload.target = self
        browserView.reload.action = #selector(reloadOrStop)
        browserView.tryAgain.target = self
        browserView.tryAgain.action = #selector(reloadOrStop)
        browserView.retryHTTPS.target = self
        browserView.retryHTTPS.action = #selector(tryHTTPS)
        browserView.address.target = self
        browserView.address.action = #selector(submitAddress)
        browserView.address.delegate = self
        browserView.findBar.search = { [weak self] in self?.find($0, backwards: $1) }
        browserView.findBar.close = { [weak self] in
            guard let self else { return }
            browserView.showFind(false)
            if let web = webView { browserView.window?.makeFirstResponder(web) }
        }
        browserView.onKey = { [weak self] in self?.handleKey($0) ?? false }
        func watch<V>(_ path: KeyPath<WKWebView, V>) {
            observers.append(web.observe(path) { [weak self] _, _ in MainActor.assumeIsolated { self?.sync() } })
        }
        watch(\.title)
        watch(\.url)
        watch(\.isLoading)
        watch(\.estimatedProgress)
        watch(\.canGoBack)
        watch(\.canGoForward)
        Self.extensions.tabOpened(web)
        sync()
    }

    // MARK: PaneContent

    var currentURL: URL? {
        failedURL ?? webView?.url.flatMap { $0.absoluteString == "about:blank" ? nil : $0 }
    }
    var title: String {
        if failedURL == nil, let t = webView?.title, !t.isEmpty { return t }
        return currentURL?.host ?? "New Tab"
    }
    var toolTip: String { currentURL?.absoluteString ?? "New Tab" }
    var icon: String { "globe" }
    var view: NSView { browserView }
    var focusView: NSView {
        if failedURL == nil, let webView, webView.url != nil { return webView }
        return browserView.address
    }
    var hasUnsavedChanges: Bool { false }
    func canClose(completion: @escaping (Bool) -> Void) { completion(true) }
    func didClose() {
        stall?.cancel()
        ssh.tabClosed(self)
        if let webView { Self.extensions.tabClosed(webView) }
        observers = []
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
    }

    /// "Open in Edge" / "Open in ego lite", for those installed, when a web page is shown.
    var externalChoices: [(title: String, run: () -> Void)] {
        guard let url = leavableURL else { return [] }
        var choices: [(title: String, run: () -> Void)] = []
        let note = via == nil ? "" : " (This Mac\u{2019}s Network)"
        if SSHBrowser.isInstalled(SSHBrowser.edgeID) { choices.append(("Open in Edge" + note, { SSHBrowser.openInEdge(url) })) }
        if SSHBrowser.isInstalled(SSHBrowser.egoLiteID) {
            choices.append(("Open in ego lite" + note, { SSHBrowser.openInEgoLite(url) }))
        }
        return choices
    }

    /// The page another browser may be given: never a host's localhost, which means this Mac there.
    var leavableURL: URL? {
        currentURL.flatMap { LinkRules.isWeb($0) && (via == nil || !LinkRules.isLoopback($0)) ? $0 : nil }
    }

    /// The toolbar's "..." menu: the extensions' items, then the other browsers.
    func pageMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let webView, let extensions = Self.extensions.toolbarMenu(for: webView) {
            for item in extensions.items {
                extensions.removeItem(item)
                menu.addItem(item)
            }
        }
        let choices = externalChoices
        if !choices.isEmpty, !menu.items.isEmpty { menu.addItem(.separator()) }
        for choice in choices { menu.addItem(ClosureMenuItem(title: choice.title, run: choice.run)) }
        if menu.items.isEmpty {
            let none = NSMenuItem(title: "No Actions", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        return menu
    }

    @objc private func showPageMenu() {
        pageMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: browserView.more.bounds.height + 4), in: browserView.more)
    }

    // MARK: Actions

    func focusAddress() {
        browserView.window?.makeFirstResponder(browserView.address)
        browserView.address.selectText(nil)
    }

    func load(_ url: URL) { load(url, trusted: true) }

    func load(_ url: URL, trusted: Bool) {
        if let refused { return showError(refused, url) }
        if trusted { openedByPage = false }
        appLoad = trusted && LinkRules.isWeb(url) ? url : nil
        browserView.address.stringValue = url.absoluteString
        // Refused here too: WebKit runs some schemes without asking the delegate.
        guard BrowserPolicy.decide(url, mainFrame: true, linkClicked: false) == .allow else { return block(url) }
        clearError()
        // The first page: keep the themed cover until it has painted.
        browserView.start.blank = true
        appData = url.scheme?.lowercased() == "data" ? url : nil
        webView?.load(URLRequest(url: url))
    }

    @objc private func submitAddress() {
        guard let url = BrowserAddress.url(for: browserView.address.stringValue, internalNames: via != nil) else { return }
        load(url)
        if let webView { browserView.window?.makeFirstResponder(webView) }
    }

    @objc func goBack() {
        // A blocked or failed load left the previous page in place: just uncover it.
        if failedURL != nil, webView?.url != nil { clearError() } else { webView?.goBack() }
    }

    @objc func goForward() { webView?.goForward() }

    @objc func reloadOrStop() {
        guard let webView else { return }
        if webView.isLoading { webView.stopLoading() }
        // Not data: the page may have asked for it, and Reload must not load it on the app's authority.
        else if let failedURL { if failedURL.scheme?.lowercased() != "data" { load(failedURL, trusted: failedTrusted) } }
        else { webView.reload() }
    }

    @objc private func tryHTTPS() {
        guard let failedURL, var parts = URLComponents(url: failedURL, resolvingAgainstBaseURL: false) else { return }
        parts.scheme = "https"
        if let url = parts.url { load(url, trusted: failedTrusted) }
    }

    private func find(_ text: String, backwards: Bool) {
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.wraps = true
        webView?.find(text, configuration: configuration) { [weak self] result in
            self?.browserView.findBar.found(result.matchFound || text.isEmpty)
        }
    }

    /// Fills the start page; servers are looked up off the main thread.
    func refreshStartPage() {
        let key = workspaceKey, folders = workspaceFolders, local = via == nil
        browserView.start.show(servers: [], recent: RecentPages.list(key))
        guard local else { return }
        Task { [weak self] in
            let servers = await Task.detached { LocalServers.find(folders: folders) }.value
            self?.browserView.start.show(servers: servers, recent: RecentPages.list(key))
        }
    }

    /// ⌘F, ⌘L, ⌘R, ⌘[, ⌘] while this tab has the keyboard (BrowserView checks that).
    private func handleKey(_ key: String) -> Bool {
        switch key {
        case "f": browserView.showFind(true)
        case "l": focusAddress()
        case "r": reloadOrStop()
        case "[": goBack()
        case "]": goForward()
        default: return false
        }
        return true
    }

    // MARK: State

    private func sync() {
        guard let webView else { return }
        let v = browserView
        if v.address.currentEditor() == nil { v.showAddress(currentURL?.absoluteString ?? "") }
        v.back.isEnabled = webView.canGoBack || (failedURL != nil && webView.url != nil)
        v.forward.isEnabled = webView.canGoForward
        v.setLoading(webView.isLoading, progress: webView.estimatedProgress)
        refreshBadge()
        onChange()
    }

    /// "via host" only where it is true: with the proxy off, only loopback pages go through the host.
    func refreshBadge() {
        let shown = ssh.preferences().proxy || currentURL.map(LinkRules.isLoopback) == true ? via : nil
        if browserView.via != shown { browserView.via = shown }
    }

    /// WebKit's spelling of an address, to know our own load again.
    private static func canonical(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        c.scheme = c.scheme?.lowercased()
        c.host = c.host?.lowercased()
        if c.path.isEmpty { c.path = "/" }
        if c.port == (c.scheme == "https" ? 443 : 80) { c.port = nil }
        return c.string ?? url.absoluteString
    }

    private func showError(_ reason: String, _ url: URL?) {
        failedURL = url
        failedTrusted = false
        browserView.showError(reason, offerHTTPS: url?.scheme?.lowercased() == "http" && reason != Self.noDownloads, url: url)
        sync()
    }

    func clearError() {
        failedURL = nil
        browserView.showError(nil, offerHTTPS: false)
    }

    private func block(_ url: URL) {
        showError("Blocked: \(url.scheme ?? "this kind of"): links can't be opened in a browser tab.", url)
    }

    private static let noDownloads = "Downloads are not supported yet"
    private var stall: Task<Void, Never>?

    private func failed(_ error: Error) {
        let e = error as NSError
        // Cancelled by us or by a newer load (102: the policy said no).
        if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
        if e.domain == "WebKitErrorDomain" && e.code == 102 { return }
        let url = e.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? webView?.url
        stall?.cancel()
        showError(e.localizedDescription, url)
        // A host tab: the server may have refused to forward; say that instead of WebKit's words.
        guard via != nil, let url else { return }
        Task { @MainActor in
            guard let why = await ssh.explain(url, in: self), failedURL == url else { return }
            let typed = failedTrusted
            showChoices(why.text, for: url, why.choices)
            failedTrusted = typed
        }
    }

    /// A refused channel is only a closed connection to WebKit, which may keep loading for a long time
    /// without ever failing: a host tab's load that has not committed asks the server.
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        stall?.cancel()
        guard via != nil else { return }
        stall = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, let url = self.webView?.url,
                  let why = await ssh.explain(url, in: self), !Task.isCancelled, self.webView?.url == url else { return }
            showChoices(why.text, for: url, why.choices)
            failedTrusted = false
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        stall?.cancel()
        // A moment for the first paint, then uncover.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            self?.browserView.start.isHidden = true
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        browserView.start.isHidden = true
        if let url = webView.url, LinkRules.isWeb(url), via == nil { RecentPages.add(url, title: webView.title ?? "", to: workspaceKey) }
    }

    // MARK: WebKit

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        // Back, forward and reload only revisit entries that were allowed once.
        let fromApp = url == appData || [WKNavigationType.backForward, .reload].contains(navigationAction.navigationType)
        if url == appData { appData = nil }
        let typed = mainFrame && appLoad.map { Self.canonical($0) == Self.canonical(url) } == true
        if typed { appLoad = nil }
        if refused != nil, url.absoluteString != "about:blank" { return decisionHandler(.cancel) }
        switch BrowserPolicy.decide(url, mainFrame: mainFrame, linkClicked: navigationAction.navigationType == .linkActivated,
                                    fromPage: !fromApp) {
        case .allow:
            if navigationAction.shouldPerformDownload {
                showError(Self.noDownloads, url)
                return decisionHandler(.cancel)
            }
            if mainFrame { clearError() }
            // Host tabs forward before loading; work sites leave Bratty from any tab.
            guard mainFrame, ssh.mustCheck(url, in: self) else { return decisionHandler(.allow) }
            // Only the user's own load is trusted: a page or a redirect asks before a new port.
            Task { @MainActor in
                switch await self.ssh.navigate(url, in: self, trusted: typed) {
                case .allow:
                    decisionHandler(self.refused == nil ? .allow : .cancel)
                case .external:
                    decisionHandler(.cancel)
                    let clicked = (webView as? GestureWebView)?.takeGesture() == true
                    // Without the user's input a page gets one window outside, not a stream of them.
                    if typed || clicked || !self.openedByPage {
                        if !typed, !clicked { self.openedByPage = true }
                        self.ssh.openExternally(url)
                    }
                case .redirect(let other):
                    decisionHandler(.cancel)
                    self.load(other, trusted: typed)
                case .problem(let why):
                    decisionHandler(.cancel)
                    self.showError(why, url)
                    self.failedTrusted = typed
                case .unshared:
                    decisionHandler(.cancel)
                    guard let d = self.ssh.destination(of: self) else { return }
                    self.ssh.offerConnect(self, d, url, trusted: typed)
                }
            }
        case .external:
            openExternal(url)
            decisionHandler(.cancel)
        case .cancel:
            // A refused frame stays empty; only the top level gets the error page.
            if mainFrame { block(url) }
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let disposition = (navigationResponse.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
        guard navigationResponse.canShowMIMEType, disposition?.lowercased().hasPrefix("attachment") != true else {
            if navigationResponse.isForMainFrame { showError(Self.noDownloads, navigationResponse.response.url) }
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        showError("The page stopped responding.", webView.url)
    }

    /// A link that wants a new window loads here.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.request.url != nil { webView.load(navigationAction.request) }
        return nil
    }

    /// Camera, microphone: no. (Screen capture has no public delegate method in the macOS SDK.)
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    /// Location: no.
    @available(macOS 27.0, *)
    @objc(webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:)
    func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }
}

/// Toolbar, progress line, find bar, page, start page and error page, in the theme's colors.
final class BrowserView: FlippedView {
    static let barHeight: CGFloat = 40
    let back = ThemedButton(symbol: "chevron.left", label: "Back (⌘[)")
    let forward = ThemedButton(symbol: "chevron.right", label: "Forward (⌘])")
    let reload = ThemedButton(symbol: "arrow.clockwise", label: "Reload (⌘R)")
    let address = AddressField()
    let more = ThemedButton(symbol: "ellipsis", label: "Page Menu")
    let findBar = PageFindBar()
    let start = BrowserStartPage(frame: .zero)
    private let lock = NSImageView()
    private var fieldRect = NSRect.zero
    private let badge = NSTextField(labelWithString: "")
    /// The host a tab goes through ("via host" beside the address); nil: an ordinary tab.
    var via: String? {
        didSet {
            badge.stringValue = via.map { "via \($0)" } ?? ""
            badge.toolTip = badge.stringValue
            needsLayout = true
        }
    }
    let progress = NSBox()
    let errorPage = FlippedView()
    private let errorTitle = NSTextField(labelWithString: "This page can’t be opened")
    private let errorHost = NSTextField(labelWithString: "")
    let errorLabel = NSTextField(wrappingLabelWithString: "")
    let retryHTTPS = ThemedButton(title: "Try https")
    let tryAgain = ThemedButton(title: "Try Again", look: .prominent)
    /// The error page's own buttons (a host tab without a connection).
    private(set) var choiceButtons: [NSButton] = []
    private var choices: [LinkChoice] = []
    var onKey: (String) -> Bool = { _ in false }
    private weak var page: NSView?
    private var fraction = 0.0

    init() {
        super.init(frame: .zero)
        address.setThemedPlaceholder("Search or enter address")
        address.isBordered = false
        address.drawsBackground = false
        address.focusRingType = .none
        address.font = BrattyTokens.Typography.field.nsFont
        address.textColor = BrattyTokens.Colors.textPrimary.nsColor
        address.usesSingleLineMode = true
        address.lineBreakMode = .byTruncatingTail
        address.cell?.isScrollable = true
        address.cell?.sendsActionOnEndEditing = false
        address.setAccessibilityLabel("Address")
        address.onFocus = { [weak self] in self?.needsDisplay = true }
        progress.boxType = .custom
        progress.borderWidth = 0
        progress.fillColor = BrattyTokens.Colors.accent.nsColor
        progress.isHidden = true
        errorTitle.font = BrattyTokens.Typography.pageTitle.nsFont
        errorTitle.textColor = BrattyTokens.Colors.textPrimary.nsColor
        errorHost.font = BrattyTokens.Typography.body.nsFont
        errorHost.textColor = BrattyTokens.Colors.textSecondary.nsColor
        errorHost.lineBreakMode = .byTruncatingMiddle
        errorLabel.textColor = BrattyTokens.Colors.textTertiary.nsColor
        errorLabel.font = BrattyTokens.Typography.body.nsFont
        for label in [errorTitle, errorHost, errorLabel] { label.alignment = .center }
        errorPage.isHidden = true
        for v in [errorTitle, errorHost, errorLabel, tryAgain, retryHTTPS] as [NSView] { errorPage.addSubview(v) }
        badge.font = BrattyTokens.Typography.rowMeta.nsFont
        badge.textColor = BrattyTokens.Colors.textSecondary.nsColor
        badge.lineBreakMode = .byTruncatingMiddle
        findBar.isHidden = true
        for v in [back, forward, reload, lock, address, badge, more, start, errorPage, findBar, progress] as [NSView] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }

    func install(_ web: NSView) {
        page = web
        addSubview(web, positioned: .below, relativeTo: start)
        underPage()
        needsLayout = true
    }

    /// What shows behind a page that has not painted.
    private func underPage() {
        guard let web = page as? WKWebView else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            web.underPageBackgroundColor = NSColor(cgColor: BrattyTokens.Colors.windowBackground.nsColor.cgColor)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        retheme()
    }

    func retheme() {
        underPage()
        showAddress(address.stringValue)
        for v in [self, start, back, forward, reload, more] as [NSView] { v.needsDisplay = true }
    }

    /// The lock and the host stand out; the rest of the address is quiet.
    func showAddress(_ text: String) {
        let url = URL(string: text)
        let secure = url?.scheme?.lowercased() == "https"
        let symbol = text.isEmpty ? "magnifyingglass" : secure ? "lock.fill" : "globe"
        lock.image = NSImage(systemSymbolName: symbol, accessibilityDescription: secure ? "Secure" : "Address")
        lock.contentTintColor = (secure ? BrattyTokens.Colors.textSecondary : BrattyTokens.Colors.textTertiary).nsColor
        guard address.currentEditor() == nil else { return }
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        let out = NSMutableAttributedString(string: text, attributes: [
            .font: BrattyTokens.Typography.field.nsFont, .paragraphStyle: p,
            .foregroundColor: (url?.host == nil ? BrattyTokens.Colors.textPrimary : BrattyTokens.Colors.textTertiary).nsColor])
        if let host = url?.host, let range = text.range(of: host, options: .caseInsensitive) {
            out.addAttribute(.foregroundColor, value: BrattyTokens.Colors.textPrimary.nsColor, range: NSRange(range, in: text))
        }
        address.attributedStringValue = out
    }

    func showFind(_ on: Bool) {
        findBar.isHidden = !on
        needsLayout = true
        if on { findBar.focus() }
    }

    func setLoading(_ loading: Bool, progress value: Double) {
        let label = loading ? "Stop" : "Reload (⌘R)"
        reload.image = NSImage(systemSymbolName: loading ? "xmark" : "arrow.clockwise", accessibilityDescription: label)
        reload.toolTip = label
        reload.setAccessibilityLabel(label)
        fraction = value
        progress.isHidden = !loading
        needsLayout = true
    }

    func showError(_ reason: String?, offerHTTPS: Bool, choices: [LinkChoice] = [], url: URL? = nil) {
        choiceButtons.forEach { $0.removeFromSuperview() }
        self.choices = choices
        choiceButtons = choices.enumerated().map { i, choice in
            let button = ThemedButton(title: choice.title, look: i == 0 ? .prominent : .bordered)
            button.target = self
            button.action = #selector(choose(_:))
            button.tag = i
            errorPage.addSubview(button)
            return button
        }
        errorLabel.stringValue = reason ?? ""
        errorHost.stringValue = url?.host.map { host in url?.port.map { "\(host):\($0)" } ?? host } ?? ""
        tryAgain.isHidden = !choices.isEmpty || url.map(LinkRules.isWeb) != true
        errorPage.isHidden = reason == nil
        page?.isHidden = reason != nil
        retryHTTPS.isHidden = !offerHTTPS
        needsLayout = true
    }

    @objc private func choose(_ sender: NSButton) {
        if choices.indices.contains(sender.tag) { choices[sender.tag].run() }
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = Self.barHeight
        for (i, b) in [back, forward, reload].enumerated() {
            b.frame = NSRect(x: 8 + CGFloat(i) * 28, y: (h - 26) / 2, width: 26, height: 26)
        }
        more.frame = NSRect(x: w - 34, y: (h - 26) / 2, width: 26, height: 26)
        let badgeWidth = via == nil ? 0 : min(160, ceil(badge.intrinsicContentSize.width))
        let left: CGFloat = 100, right = w - 42 - (via == nil ? 0 : badgeWidth + 6)
        let width = max(0, min(680, right - left))
        // Centered in the tab when there is room, else between the buttons.
        let x = min(max(left, (w - width) / 2), max(left, right - width))
        fieldRect = NSRect(x: x, y: (h - 28) / 2, width: width, height: 28)
        lock.frame = NSRect(x: x + 9, y: (h - 13) / 2, width: 13, height: 13)
        address.frame = NSRect(x: x + 28, y: (h - 16) / 2, width: max(0, width - 36), height: 16)
        badge.frame = NSRect(x: fieldRect.maxX + 6, y: (h - 15) / 2, width: badgeWidth, height: 15)
        progress.frame = NSRect(x: 0, y: h - 2, width: w * fraction, height: 2)
        let find: CGFloat = findBar.isHidden ? 0 : PageFindBar.height
        findBar.frame = NSRect(x: 0, y: h, width: w, height: find)
        let body = NSRect(x: 0, y: h + find, width: w, height: max(0, bounds.height - h - find))
        page?.frame = body
        start.frame = body
        errorPage.frame = body
        let textWidth = max(0, min(440, w - 48))
        var y = max(24, body.height * 0.2)
        for (label, gap) in [(errorTitle, 10.0), (errorHost, 6.0), (errorLabel, 20.0)] {
            guard !label.stringValue.isEmpty else { continue }
            let height = label.sizeThatFits(NSSize(width: textWidth, height: 1000)).height
            label.frame = NSRect(x: (w - textWidth) / 2, y: y, width: textWidth, height: height)
            y += height + gap
        }
        let row = [tryAgain, retryHTTPS].filter { !$0.isHidden }
        row.forEach { $0.sizeToFit() }
        var rx = (w - row.reduce(-8) { $0 + $1.frame.width + 8 }) / 2
        for button in row {
            button.setFrameOrigin(NSPoint(x: rx, y: y))
            rx += button.frame.width + 8
        }
        if !row.isEmpty { y += 32 }
        // Stacked: a host name can make a title wide.
        for button in choiceButtons {
            button.sizeToFit()
            let width = min(button.frame.width, max(0, w - 16))
            button.frame = NSRect(x: (w - width) / 2, y: y, width: width, height: button.frame.height)
            y += button.frame.height + 8
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        BrattyTokens.Colors.windowBackground.nsColor.setFill()
        bounds.intersection(dirtyRect).fill()
        let field = NSBezierPath(roundedRect: fieldRect.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: BrattyTokens.Radius.field, yRadius: BrattyTokens.Radius.field)
        BrattyTokens.Colors.fieldBackground.nsColor.setFill()
        field.fill()
        (address.currentEditor() == nil ? BrattyTokens.Colors.border : BrattyTokens.Colors.focusRing).nsColor.setStroke()
        field.stroke()
        BrattyTokens.Colors.separator.nsColor.setFill()
        NSRect(x: 0, y: Self.barHeight - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
    }

    /// Ahead of the menu, and only while this tab has the keyboard: the terminal keeps these keys.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           let first = window?.firstResponder as? NSView, first.isDescendant(of: self),
           let key = event.charactersIgnoringModifiers, onKey(key) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Find in page: Return for the next match, Escape to close.
final class PageFindBar: FlippedView, NSTextFieldDelegate {
    static let height: CGFloat = 34
    var search: (String, Bool) -> Void = { _, _ in }
    var close: () -> Void = {}
    private let field = NSTextField()
    private let status = NSTextField(labelWithString: "")
    private let previous = ThemedButton(symbol: "chevron.up", label: "Previous Match")
    private let next = ThemedButton(symbol: "chevron.down", label: "Next Match")
    private let done = ThemedButton(symbol: "xmark", label: "Close Find Bar")

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.setThemedPlaceholder("Find in page")
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = BrattyTokens.Typography.field.nsFont
        field.textColor = BrattyTokens.Colors.textPrimary.nsColor
        field.delegate = self
        status.font = BrattyTokens.Typography.rowMeta.nsFont
        status.textColor = BrattyTokens.Colors.textTertiary.nsColor
        for b in [previous, next, done] { b.target = self; b.action = #selector(pressed(_:)) }
        for v in [field, status, previous, next, done] as [NSView] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }

    func focus() {
        window?.makeFirstResponder(field)
        field.selectText(nil)
    }
    func found(_ yes: Bool) { status.stringValue = yes ? "" : "No matches" }

    @objc private func pressed(_ sender: NSButton) {
        if sender === done { close() } else { search(field.stringValue, sender === previous) }
    }

    func controlTextDidChange(_ notification: Notification) { search(field.stringValue, false) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(cancelOperation(_:)) { close(); return true }
        if selector == #selector(insertNewline(_:)) { search(field.stringValue, false); return true }
        return false
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        for (i, b) in [done, next, previous].enumerated() { b.frame = NSRect(x: w - 34 - CGFloat(i) * 28, y: 4, width: 26, height: 26) }
        status.frame = NSRect(x: w - 180, y: 10, width: 84, height: 14)
        field.frame = NSRect(x: 16, y: 9, width: max(0, w - 204), height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        BrattyTokens.Colors.fieldBackground.nsColor.setFill()
        bounds.fill()
        BrattyTokens.Colors.separator.nsColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
    }
}

extension NSTextField {
    /// The system's placeholder gray follows the appearance, not the theme: unreadable on themed fields.
    func setThemedPlaceholder(_ text: String) {
        placeholderAttributedString = NSAttributedString(string: text, attributes: [
            .foregroundColor: BrattyTokens.Colors.textTertiary.nsColor,
            .font: font ?? BrattyTokens.Typography.field.nsFont])
    }
}

/// Selects all when clicked into.
final class AddressField: NSTextField {
    var onFocus: () -> Void = {}
    override func becomeFirstResponder() -> Bool {
        defer { onFocus() }
        return super.becomeFirstResponder()
    }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocus()
    }
    override func mouseDown(with event: NSEvent) {
        let editing = currentEditor() != nil
        super.mouseDown(with: event)
        if !editing { currentEditor()?.selectAll(nil) }
    }
}

extension BrowserTab: ThemedContent {
    func themeChanged(_ background: NSColor?) {
        browserView.adoptAppearance(on: background)
        browserView.retheme()
    }
}

extension BrowserTab: SSHBrowserTab {
    func showProblem(_ reason: String, for url: URL) {
        showError(reason, url)
        failedTrusted = true
    }

    func showChoices(_ text: String, for url: URL?, _ choices: [LinkChoice]) {
        webView?.stopLoading()
        failedURL = url
        failedTrusted = true
        browserView.showError(text, offerHTTPS: false, choices: choices, url: url)
        sync()
    }

    func clearProblem() {
        clearError()
        sync()
    }

    func protect(_ list: WKContentRuleList) {
        refused = nil
        guard let controller = webView?.configuration.userContentController else { return }
        // Added before the old one goes: never a moment without rules.
        controller.add(list)
        if let rules, rules.identifier != list.identifier { controller.remove(rules) }
        rules = list
    }

    func refuse(_ reason: String) {
        guard refused == nil else { return }
        refused = reason
        webView?.stopLoading()
        // Drops a page that is already running under older rules.
        webView?.load(URLRequest(url: URL(string: "about:blank")!))
        showError(reason, nil)
    }
}

extension BrattyController {
    /// A pane strip's globe button (that pane) and File > New Browser Tab (the focused one).
    @discardableResult
    func openBrowserTab(in target: Pane? = nil) -> Pane? {
        guard let pane = target ?? model.selected?.focusedPane else { return nil }
        // An ssh pane's new tab goes through its host, "via" badge and all.
        let ssh = linkBrowser ?? .shared
        if ssh.preferences().sshLinks, let d = linkDestination(for: pane) {
            guard let tab = ssh.openBlank(in: pane, destination: d) else { return nil }
            let opened = contentPanes.first { $0.content === tab }
            (opened?.content as? BrowserTab)?.focusAddress()
            return opened
        }
        let browser = BrowserTab()
        guard let tab = showBrowser(browser, in: pane) else { return nil }
        browser.focusAddress()
        return tab
    }

    /// `browser` as a tab next to `pane`, in that pane's workspace.
    func showBrowser(_ browser: BrowserTab, in pane: Pane) -> Pane? {
        browser.browserView.adoptAppearance(on: pane.surface.terminalBackground ?? runtime.background)
        guard let tab = openContentTab(browser, in: pane) else { return nil }
        browser.workspaceKey = pane.workspace.map { "\($0.id)" } ?? ""
        browser.workspaceFolders = pane.workspace?.panes.compactMap(\.cwd) ?? []
        browser.refreshStartPage()
        browser.onChange = { [weak self] in self?.refreshPaneChrome() }
        return tab
    }

    var focusedBrowser: BrowserTab? { model.selected?.focusedPane?.content as? BrowserTab }
    @objc func menuOpenInEdge(_ s: Any?) { focusedBrowser?.leavableURL.map { _ = SSHBrowser.openInEdge($0) } }
    @objc func menuOpenInEgoLite(_ s: Any?) { focusedBrowser?.leavableURL.map { _ = SSHBrowser.openInEgoLite($0) } }

    @objc func menuNewBrowserTab(_ s: Any?) { openBrowserTab() }

    @objc func menuClearBrowsingData(_ s: Any?) {
        guard BrowserTab.confirmClear() else { return }
        SSHBrowser.clearAllData()
    }
}
