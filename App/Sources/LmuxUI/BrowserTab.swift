import AppKit
import LmuxTokens
import WebKit

// A browser tab: a content tab (see ContentTab.swift) hosting a WKWebView. No bridge, no injected
// scripts, no downloads; http, https, about and data only in the main frame. The default website
// data store persists sign-ins. Nothing WebKit exists until the first tab opens.

/// What the address field's text means.
enum BrowserAddress {
    /// Schemes written without "//". Anything else before a colon is a host ("localhost:3000").
    private static let opaque: Set<String> = ["about", "data", "mailto", "tel", "javascript", "file"]

    static func url(for input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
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

    override init() {
        super.init()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame: .zero, configuration: configuration)
        Self.webViewsMade += 1
        web.navigationDelegate = self
        web.uiDelegate = self
        webView = web
        browserView.install(web)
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
        sync()
    }

    // MARK: PaneContent

    private var currentURL: URL? {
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
        observers = []
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
    }

    // MARK: Actions

    func focusAddress() {
        browserView.window?.makeFirstResponder(browserView.address)
        browserView.address.selectText(nil)
    }

    func load(_ url: URL) {
        browserView.address.stringValue = url.absoluteString
        // Refused here too: WebKit runs some schemes without asking the delegate.
        guard BrowserPolicy.decide(url, mainFrame: true, linkClicked: false) == .allow else { return block(url) }
        clearError()
        appData = url.scheme?.lowercased() == "data" ? url : nil
        webView?.load(URLRequest(url: url))
    }

    @objc private func submitAddress() {
        guard let url = BrowserAddress.url(for: browserView.address.stringValue) else { return }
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
        else if let failedURL { if failedURL.scheme?.lowercased() != "data" { load(failedURL) } }
        else { webView.reload() }
    }

    @objc private func tryHTTPS() {
        guard let failedURL, var parts = URLComponents(url: failedURL, resolvingAgainstBaseURL: false) else { return }
        parts.scheme = "https"
        if let url = parts.url { load(url) }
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
        onChange()
    }

    private func showError(_ reason: String, _ url: URL?) {
        failedURL = url
        browserView.showError(reason, offerHTTPS: url?.scheme?.lowercased() == "http" && reason != Self.noDownloads)
        sync()
    }

    private func clearError() {
        failedURL = nil
        browserView.showError(nil, offerHTTPS: false)
    }

    private func block(_ url: URL) {
        showError("Blocked: \(url.scheme ?? "this kind of"): links can't be opened in a browser tab.", url)
    }

    private static let noDownloads = "Downloads are not supported yet"

    private func failed(_ error: Error) {
        let e = error as NSError
        // Cancelled by us or by a newer load (102: the policy said no).
        if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
        if e.domain == "WebKitErrorDomain" && e.code == 102 { return }
        showError(e.localizedDescription, e.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? webView?.url)
    }

    // MARK: WebKit

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
        let mainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        // Back, forward and reload only revisit entries that were allowed once.
        let fromApp = url == appData || [WKNavigationType.backForward, .reload].contains(navigationAction.navigationType)
        if url == appData { appData = nil }
        switch BrowserPolicy.decide(url, mainFrame: mainFrame, linkClicked: navigationAction.navigationType == .linkActivated,
                                    fromPage: !fromApp) {
        case .allow:
            if navigationAction.shouldPerformDownload {
                showError(Self.noDownloads, url)
                return decisionHandler(.cancel)
            }
            if mainFrame { clearError() }
            decisionHandler(.allow)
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
    let progress = NSBox()
    let errorPage = FlippedView()
    let errorLabel = NSTextField(wrappingLabelWithString: "")
    let retryHTTPS = NSButton(title: "Try https", target: nil, action: nil)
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
        for v in [back, forward, reload, address, errorPage, progress] as [NSView] { addSubview(v) }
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

    func showError(_ reason: String?, offerHTTPS: Bool) {
        errorLabel.stringValue = reason ?? ""
        errorPage.isHidden = reason == nil
        page?.isHidden = reason != nil
        retryHTTPS.isHidden = !offerHTTPS
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = Self.barHeight
        for (i, b) in [back, forward, reload].enumerated() {
            b.frame = NSRect(x: 6 + CGFloat(i) * 28, y: (h - 24) / 2, width: 24, height: 24)
        }
        address.frame = NSRect(x: 96, y: (h - 22) / 2, width: max(0, w - 104), height: 22)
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

extension LmuxController {
    /// The globe button and File > New Browser Tab.
    @discardableResult
    func openBrowserTab() -> Pane? {
        guard let pane = model.selected?.focusedPane else { return nil }
        let browser = BrowserTab()
        browser.browserView.adoptAppearance(on: pane.surface.terminalBackground ?? runtime.background)
        guard let tab = openContentTab(browser, in: pane) else { return nil }
        browser.onChange = { [weak self] in self?.refreshPaneChrome() }
        browser.focusAddress()
        return tab
    }

    @objc func menuNewBrowserTab(_ s: Any?) { openBrowserTab() }

    @objc func menuClearBrowsingData(_ s: Any?) {
        guard BrowserTab.confirmClear() else { return }
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                                modifiedSince: .distantPast) {}
    }
}
