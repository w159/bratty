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
        browserView.via = via
        browserView.more.target = self
        browserView.more.action = #selector(showPageMenu)
        browserView.back.target = self
        browserView.back.action = #selector(goBack)
        browserView.forward.target = self
        browserView.forward.action = #selector(goForward)
        browserView.reload.target = self
        browserView.reload.action = #selector(reloadOrStop)
        browserView.retryHTTPS.target = self
        browserView.retryHTTPS.action = #selector(tryHTTPS)
        browserView.address.target = self
        browserView.address.action = #selector(submitAddress)
        browserView.address.delegate = self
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

    /// ⌘L, ⌘R, ⌘[, ⌘] while this tab has the keyboard (BrowserView checks that).
    private func handleKey(_ key: String) -> Bool {
        switch key {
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
        if v.address.currentEditor() == nil { v.address.stringValue = currentURL?.absoluteString ?? "" }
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
        browserView.showError(reason, offerHTTPS: url?.scheme?.lowercased() == "http" && reason != Self.noDownloads)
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

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { stall?.cancel() }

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

/// Toolbar, progress bar, page and error page.
final class BrowserView: FlippedView {
    static let barHeight: CGFloat = 36
    let back = BrowserView.button("chevron.left", "Back (⌘[)")
    let forward = BrowserView.button("chevron.right", "Forward (⌘])")
    let reload = BrowserView.button("arrow.clockwise", "Reload (⌘R)")
    let address = AddressField()
    let more = BrowserView.button("ellipsis.circle", "Page Menu")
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
    let errorLabel = NSTextField(wrappingLabelWithString: "")
    let retryHTTPS = NSButton(title: "Try https", target: nil, action: nil)
    /// The error page's own buttons (a host tab without a connection).
    private(set) var choiceButtons: [NSButton] = []
    private var choices: [LinkChoice] = []
    var onKey: (String) -> Bool = { _ in false }
    private weak var page: NSView?
    private var fraction = 0.0

    init() {
        super.init(frame: .zero)
        address.placeholderString = "Search or enter address"
        address.bezelStyle = .roundedBezel
        address.usesSingleLineMode = true
        address.lineBreakMode = .byTruncatingTail
        address.cell?.isScrollable = true
        address.cell?.sendsActionOnEndEditing = false
        address.setAccessibilityLabel("Address")
        progress.boxType = .custom
        progress.borderWidth = 0
        progress.fillColor = .controlAccentColor
        progress.isHidden = true
        errorLabel.alignment = .center
        errorLabel.textColor = .secondaryLabelColor
        errorPage.isHidden = true
        errorPage.addSubview(errorLabel)
        errorPage.addSubview(retryHTTPS)
        badge.font = .systemFont(ofSize: 11)
        badge.textColor = .secondaryLabelColor
        badge.lineBreakMode = .byTruncatingMiddle
        for v in [back, forward, reload, address, badge, more, errorPage, progress] as [NSView] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func button(_ symbol: String, _ label: String) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!, target: nil, action: nil)
        b.isBordered = false
        b.toolTip = label
        b.setAccessibilityLabel(label)
        return b
    }

    func install(_ web: NSView) {
        page = web
        addSubview(web, positioned: .below, relativeTo: errorPage)
        needsLayout = true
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

    func showError(_ reason: String?, offerHTTPS: Bool, choices: [LinkChoice] = []) {
        choiceButtons.forEach { $0.removeFromSuperview() }
        self.choices = choices
        choiceButtons = choices.enumerated().map { i, choice in
            let button = NSButton(title: choice.title, target: self, action: #selector(choose(_:)))
            button.tag = i
            errorPage.addSubview(button)
            return button
        }
        errorLabel.stringValue = reason ?? ""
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
            b.frame = NSRect(x: 6 + CGFloat(i) * 28, y: (h - 24) / 2, width: 24, height: 24)
        }
        let badgeWidth = via == nil ? 0 : min(160, ceil(badge.intrinsicContentSize.width))
        address.frame = NSRect(x: 96, y: (h - 22) / 2, width: max(0, w - 134 - (via == nil ? 0 : badgeWidth + 6)), height: 22)
        badge.frame = NSRect(x: address.frame.maxX + 6, y: (h - 15) / 2, width: badgeWidth, height: 15)
        more.frame = NSRect(x: w - 30, y: (h - 24) / 2, width: 24, height: 24)
        progress.frame = NSRect(x: 0, y: h - 2, width: w * fraction, height: 2)
        let body = NSRect(x: 0, y: h, width: w, height: max(0, bounds.height - h))
        page?.frame = body
        errorPage.frame = body
        let textWidth = max(0, min(420, w - 40))
        let textHeight = errorLabel.sizeThatFits(NSSize(width: textWidth, height: 1000)).height
        let top = max(20, body.height / 3)
        errorLabel.frame = NSRect(x: (w - textWidth) / 2, y: top, width: textWidth, height: textHeight)
        retryHTTPS.sizeToFit()
        retryHTTPS.frame.origin = NSPoint(x: (w - retryHTTPS.frame.width) / 2, y: top + textHeight + 12)
        // Stacked: a host name can make a title wide.
        var y = top + textHeight + 12
        for button in choiceButtons {
            button.sizeToFit()
            let width = min(button.frame.width, max(0, w - 16))
            button.frame = NSRect(x: (w - width) / 2, y: y, width: width, height: button.frame.height)
            y += button.frame.height + 8
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.intersection(dirtyRect).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: Self.barHeight - 1, width: bounds.width, height: 1).fill()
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

/// Selects all when clicked into.
final class AddressField: NSTextField {
    override func mouseDown(with event: NSEvent) {
        let editing = currentEditor() != nil
        super.mouseDown(with: event)
        if !editing { currentEditor()?.selectAll(nil) }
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
        browserView.showError(text, offerHTTPS: false, choices: choices)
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
