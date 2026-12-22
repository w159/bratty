import AppKit
import BrattyTokens
@preconcurrency import WebKit
@testable import BrattyUI

// `bratty-apptest --browser`: the browser tab, with loadHTMLString / data: / about: pages only (no
// network), and `--browser-shots <dir>`: its PNGs (2x). The window is never ordered front.

@MainActor
private func browser(_ pane: Pane?) -> BrowserTab? { pane?.content as? BrowserTab }

@MainActor
private func webViews(in view: NSView) -> Int {
    (view is WKWebView ? 1 : 0) + view.subviews.reduce(0) { $0 + webViews(in: $1) }
}

/// Call the real permission delegate method (WebKit's origin and frame can't be made here; it
/// ignores them) and report what it answered.
@MainActor
private func mediaDecision(_ tab: BrowserTab, _ type: WKMediaCaptureType) -> Int? {
    let sel = NSSelectorFromString("webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:")
    guard let web = tab.webView, tab.responds(to: sel), let imp = tab.method(for: sel) else { return nil }
    typealias Fn = @convention(c) (AnyObject, Selector, AnyObject, AnyObject?, AnyObject?, Int,
                                   @convention(block) (Int) -> Void) -> Void
    var answer: Int?
    unsafeBitCast(imp, to: Fn.self)(tab, sel, web, nil, nil, type.rawValue) { answer = $0 }
    return answer
}

/// The same for location (a public delegate method from macOS 27).
@MainActor
private func locationDecision(_ tab: BrowserTab) -> Int? {
    let sel = NSSelectorFromString("webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:")
    guard let web = tab.webView, tab.responds(to: sel), let imp = tab.method(for: sel) else { return nil }
    typealias Fn = @convention(c) (AnyObject, Selector, AnyObject, AnyObject?, AnyObject?,
                                   @convention(block) (Int) -> Void) -> Void
    var answer: Int?
    unsafeBitCast(imp, to: Fn.self)(tab, sel, web, nil, nil) { answer = $0 }
    return answer
}

private let page = """
<html><head><meta name="color-scheme" content="light dark"><title>Release notes</title>
<style>body { font: 14px -apple-system; margin: 28px; }</style></head>
<body><h1>Release notes</h1><p>The browser tab sits next to the terminal.</p>
<a id="mail" href="mailto:a@example.invalid">Write to us</a>
<a id="new" target="_blank" href="about:blank#popup">Open in a new window</a>
<a id="newdata" target="_blank" href="data:text/html,<title>Evil</title>">Data in a new window</a></body></html>
"""

@MainActor
private func data(_ title: String) -> URL { URL(string: "data:text/html,%3Ctitle%3E\(title)%3C%2Ftitle%3E\(title)")! }

@MainActor
func runBrowser() async -> Int32 {
    let r = Report()
    let c = makeController()
    r.section = "browser"
    let ws = c.model.selected!
    let terminal = ws.focusedPane!
    _ = await sinks.waitReady(terminal.id)
    c.root.layoutSubtreeIfNeeded()

    r.check("no web view exists before the first browser tab",
            BrowserTab.webViewsMade == 0 && webViews(in: c.window.contentView!) == 0)

    // Address parsing.
    for (input, expected) in [
        ("localhost:3000", "http://localhost:3000"), ("localhost", "http://localhost"),
        ("127.0.0.1:8080/x", "http://127.0.0.1:8080/x"), ("192.168.1.5", "http://192.168.1.5"),
        ("172.20.0.1", "http://172.20.0.1"), ("8.8.8.8", "https://8.8.8.8"),
        ("example.com", "https://example.com"), ("example.com/path", "https://example.com/path"),
        ("http://x.test/a b", "http://x.test/a%20b"), ("about:blank", "about:blank"),
        ("how to exit vim", "https://duckduckgo.com/?q=how%20to%20exit%20vim"),
        ("c++ & c#", "https://duckduckgo.com/?q=c%2B%2B%20%26%20c%23"), ("3.14", "https://duckduckgo.com/?q=3.14"),
        ("file:///etc/passwd", "file:///etc/passwd"), (" javascript:alert(1)", "javascript:alert(1)"),
    ] {
        let got = BrowserAddress.url(for: input)?.absoluteString
        r.check("address \"\(input)\"", got == expected, got ?? "nil")
    }
    r.check("an empty address is nothing", BrowserAddress.url(for: "  ") == nil)

    // Navigation policy.
    func decide(_ s: String, main: Bool = true, click: Bool = false) -> BrowserPolicy {
        BrowserPolicy.decide(URL(string: s)!, mainFrame: main, linkClicked: click)
    }
    r.check("policy allows http, https, about, data",
            ["http://a.test", "https://a.test", "about:blank", "data:text/html,x"].allSatisfy { decide($0) == .allow })
    r.check("policy cancels file, javascript and custom schemes",
            ["file:///etc/passwd", "javascript:alert(1)", "slack://open", "x-apple.systempreferences:x"].allSatisfy { decide($0) == .cancel })
    r.check("a clicked mailto / tel link goes to the system, an unprompted one nowhere",
            decide("mailto:a@b.test", click: true) == .external && decide("tel:1", click: true) == .external
                && decide("mailto:a@b.test") == .cancel)
    r.check("subframes allow http, https, data, blob, about:blank and about:srcdoc",
            ["http://a.test", "https://a.test", "data:text/html,x", "blob:https://a.test/1", "about:blank", "about:srcdoc"]
                .allSatisfy { decide($0, main: false) == .allow })
    r.check("subframes cancel every other scheme",
            ["file:///etc/passwd", "javascript:alert(1)", "slack://open", "about:config"]
                .allSatisfy { decide($0, main: false) == .cancel })
    r.check("blob: is for subframes only", decide("blob:https://a.test/1") == .cancel)
    r.check("a page may not send the top level to data:",
            BrowserPolicy.decide(URL(string: "data:text/html,x")!, mainFrame: true, linkClicked: false, fromPage: true) == .cancel)

    // Info.plist.
    let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../scripts/bundle.sh").standardized
    let plist = (try? String(contentsOf: script, encoding: .utf8)) ?? ""
    r.check("Info.plist has NSAllowsLocalNetworking and not NSAllowsArbitraryLoads",
            plist.contains("<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>")
                && !plist.contains("NSAllowsArbitraryLoads"))

    // The globe on a pane's tab strip opens in THAT pane, not the focused one.
    let bs = BrattyTokens.Layout.titlebarButtonSize
    r.check("the titlebar has three buttons (no globe)", TitlebarCluster.width == 3 * bs + 4)
    guard let other = c.split(terminal, .right) else { r.check("split", false); return finish(r, c) }
    _ = await sinks.waitReady(other.id)
    c.root.layoutSubtreeIfNeeded()
    let strip = terminal.view.tabStrip!
    strip.layoutSubtreeIfNeeded()
    await click(strip, at: NSPoint(x: strip.buttonRect(3).midX, y: strip.bounds.midY))
    _ = await waitFor { !c.contentPanes.isEmpty }
    await sleepMs(200)
    r.check("the strip's globe opens one browser tab in that (unfocused) pane",
            c.contentPanes.count == 1 && ws.focusedPane === c.contentPanes.first && ws.root.find(terminal)?.tabs.count == 2
                && ws.root.find(other)?.tabs.count == 1,
            "\(c.contentPanes.count)")
    c.closePane(other)
    c.root.layoutSubtreeIfNeeded()
    guard let tab = c.contentPanes.first, let b = browser(tab), let web = b.webView else {
        r.check("there is a browser tab", false)
        return finish(r, c)
    }
    func addressFocused() -> Bool { (c.window.firstResponder as? NSView)?.isDescendant(of: b.browserView.address) == true }
    r.check("…its address field has the keyboard", addressFocused(), String(describing: c.window.firstResponder))
    r.check("…titled New Tab with the globe icon", b.title == "New Tab" && b.icon == "globe" && b.toolTip == "New Tab")
    r.check("…developer extras off", !web.isInspectable)
    for type in [WKMediaCaptureType.camera, .microphone, .cameraAndMicrophone] {
        r.check("capture type \(type.rawValue) is denied", mediaDecision(b, type) == WKPermissionDecision.deny.rawValue,
                "\(String(describing: mediaDecision(b, type)))")
    }
    if #available(macOS 27.0, *) {
        r.check("location is denied", locationDecision(b) == WKPermissionDecision.deny.rawValue,
                "\(String(describing: locationDecision(b)))")
    }

    // Title follows the page.
    web.loadHTMLString(page, baseURL: nil)
    _ = await waitFor(10) { b.title == "Release notes" && !web.isLoading }
    r.check("the title follows the page's title", b.title == "Release notes", b.title)

    // Two loads, back and forward.
    b.load(data("One"))
    _ = await waitFor(10) { web.title == "One" && !web.isLoading }
    b.load(data("Two"))
    _ = await waitFor(10) { web.title == "Two" && !web.isLoading }
    let view = b.browserView
    r.check("after two loads Back is on, Forward off", view.back.isEnabled && !view.forward.isEnabled)
    r.check("the field and tooltip show the URL",
            view.address.stringValue == web.url?.absoluteString && b.toolTip == web.url?.absoluteString, view.address.stringValue)
    c.window.makeFirstResponder(web)
    await cmd("[", window: c.window)
    _ = await waitFor(10) { web.title == "One" && view.forward.isEnabled }
    r.check("⌘[ goes back, Forward comes on", web.title == "One" && view.forward.isEnabled, web.title ?? "")
    await cmd("]", window: c.window)
    _ = await waitFor(10) { web.title == "Two" }
    r.check("⌘] goes forward", web.title == "Two", web.title ?? "")
    await cmd("l", window: c.window)
    r.check("⌘L focuses the address field", addressFocused())
    let selection = view.address.currentEditor()?.selectedRange.length
    r.check("…with all of it selected", selection == (view.address.stringValue as NSString).length, "\(String(describing: selection))")

    // The keys are the terminal's when it has the keyboard.
    c.selectTab(terminal)
    await cmd("[", window: c.window)
    await sleepMs(300)
    r.check("⌘[ with the terminal focused leaves the page alone", web.title == "Two" && !web.canGoForward, web.title ?? "")
    c.selectTab(tab)

    // Return in the field.
    await cmd("l", window: c.window)
    view.address.currentEditor()?.string = "data:text/html,<title>Typed</title>"
    (view.address.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    _ = await waitFor(10) { web.title == "Typed" }
    r.check("Return in the address field loads", web.title == "Typed", web.title ?? "")

    // Refused addresses are never loaded.
    for input in ["file:///etc/passwd", " javascript:alert(1)"] {
        let before = web.url
        b.load(BrowserAddress.url(for: input)!)
        await sleepMs(200)
        r.check("\"\(input)\" shows the error page and loads nothing",
                !view.errorPage.isHidden && view.errorLabel.stringValue.hasPrefix("Blocked") && web.url == before
                    && view.retryHTTPS.isHidden, view.errorLabel.stringValue)
    }
    b.goBack()
    r.check("Back uncovers the page under the error", view.errorPage.isHidden && !web.isHidden && web.title == "Typed")

    // The page's own navigations go through the same policy.
    web.load(URLRequest(url: URL(string: "slack://open")!))
    _ = await waitFor { !view.errorPage.isHidden }
    r.check("a custom-scheme navigation is cancelled", view.errorLabel.stringValue.hasPrefix("Blocked: slack"), view.errorLabel.stringValue)

    var opened: [URL] = []
    b.openExternal = { opened.append($0) }
    web.loadHTMLString(page, baseURL: nil)
    _ = await waitFor(10) { web.title == "Release notes" && !web.isLoading }
    _ = try? await web.evaluateJavaScript("document.getElementById('mail').click(); 1")
    _ = await waitFor { !opened.isEmpty }
    r.check("a clicked mailto link is handed to the system", opened.map(\.scheme) == ["mailto"] && web.title == "Release notes", "\(opened)")
    _ = try? await web.evaluateJavaScript("document.getElementById('new').click(); 1")
    _ = await waitFor(10) { web.url?.absoluteString == "about:blank#popup" }
    r.check("a new-window link loads in the same tab",
            web.url?.absoluteString == "about:blank#popup" && c.contentPanes.count == 1, web.url?.absoluteString ?? "")

    // Web content may not send the top level to data:.
    for (label, script) in [("a data: link to a new window", "document.getElementById('newdata').click(); 1"),
                            ("a script's data: navigation", "location.href = 'data:text/html,<title>Evil</title>'; 1")] {
        web.loadHTMLString(page, baseURL: nil)
        _ = await waitFor(10) { web.title == "Release notes" && !web.isLoading }
        _ = try? await web.evaluateJavaScript(script)
        await sleepMs(700)
        r.check("\(label) is not loaded", web.title == "Release notes" && c.contentPanes.count == 1, web.title ?? "")
        if !view.errorPage.isHidden {
            b.reloadOrStop()
            await sleepMs(500)
            r.check("…and Reload does not load it either", web.title == "Release notes", web.title ?? "")
        }
    }

    b.load(URL(string: "data:application/octet-stream,abc")!)
    _ = await waitFor { !view.errorPage.isHidden }
    r.check("a download says it isn't supported", view.errorLabel.stringValue == "Downloads are not supported yet",
            view.errorLabel.stringValue)

    let refused = URL(string: "http://127.0.0.1:1/")!  // (handed to the delegate; nothing is loaded)
    b.webView(web, didFailProvisionalNavigation: nil, withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost,
        userInfo: [NSURLErrorFailingURLErrorKey: refused, NSLocalizedDescriptionKey: "Could not connect to the server."]))
    r.check("a failed plain-http load offers Try https",
            !view.errorPage.isHidden && !view.retryHTTPS.isHidden && view.errorLabel.stringValue == "Could not connect to the server.")

    // A content tab everywhere the editor is.
    let listed = (c.handleControl(["cmd": "list"])["workspaces"] as? [[String: Any]])?.first?["panes"] as? [[String: Any]]
    r.check("bratty list leaves the browser out", listed?.compactMap { $0["id"] as? String } == [terminal.id] && listed?.first?["tabs"] as? Int == 1)
    let saved = c.snapshotLayout().workspaces.first?.root
    r.check("the saved layout leaves it out", saved?.pane?.id == terminal.id && saved?.tabs == nil
            && c.snapshotLayout().workspaces.first?.focusedPane == nil)
    r.check("the activity tick reads terminals only", ws.terminalPanes.map(\.id) == [terminal.id] && ws.primary === terminal)
    r.check("…and the quit confirmation", !c.panesNeedingQuitConfirmation.contains { $0 === tab })

    // Closing: no question.
    c.requestClosePane(tab)
    r.check("closing asks nothing and removes the tab", c.contentPanes.isEmpty && b.webView == nil)

    // The menu item (by its key).
    c.selectTab(terminal)
    await cmd("b", option: true, window: c.window)
    _ = await waitFor { !c.contentPanes.isEmpty }
    r.check("⌥⌘B (menu) opens one browser tab in the focused pane",
            c.contentPanes.count == 1 && ws.focusedPane === c.contentPanes.first && ws.root.find(terminal)?.tabs.count == 2)
    let titles = NSApp.mainMenu?.items.flatMap { $0.submenu?.items.map(\.title) ?? [] } ?? []
    r.check("the menus hold New Browser Tab and Clear Browsing Data…",
            titles.contains("New Browser Tab") && titles.contains("Clear Browsing Data…"))
    var asked = 0
    BrowserTab.confirmClear = { asked += 1; return false }
    c.menuClearBrowsingData(nil)
    r.check("Clear Browsing Data asks first", asked == 1)
    // (A second tab: nothing here holds its web view, as `web` does the first's.)
    weak let released: WKWebView? = browser(c.contentPanes.first)?.webView
    r.check("the second tab has a web view", released != nil)
    released?.loadHTMLString(page, baseURL: nil)
    await sleepMs(500)
    if let t = c.contentPanes.first { c.closePane(t) }
    r.check("closing releases the web view", await releasedSoon { released == nil })
    return finish(r, c)
}

/// WebKit lets go a few run loop turns later.
@MainActor
private func releasedSoon(_ gone: () -> Bool) async -> Bool {
    _ = await waitFor(5, gone)
    return gone()
}

@MainActor
func runBrowserShots(_ dir: URL) async -> Int32 {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let c = makeController()
    let terminal = c.model.selected!.focusedPane!
    _ = await sinks.waitReady(terminal.id)
    var ok = true
    func shoot(_ view: NSView, _ rect: NSRect, _ name: String, web: WKWebView? = nil) async {
        view.layoutSubtreeIfNeeded()
        view.display()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width) * 2, pixelsHigh: Int(rect.height) * 2,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = rect.size
        view.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: rect, to: rep) }
        // cacheDisplay leaves a web view blank (it draws out of process): WebKit's own snapshot of
        // the same page goes into the web view's frame.
        if let web, !web.isHidden, let image = try? await web.takeSnapshot(configuration: nil) {
            var f = web.convert(web.bounds, to: view)
            if view.isFlipped { f.origin.y = rect.height - f.maxY }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: f)
            NSGraphicsContext.restoreGraphicsState()
        }
        let out = dir.appendingPathComponent(name)
        do { try rep.representation(using: .png, properties: [:])!.write(to: out); print("wrote \(out.path)") }
        catch { print("FAIL  [browser-shots] \(error)"); ok = false }
    }
    for dark in [true, false] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let suffix = dark ? "dark" : "light"
        c.selectTab(terminal)
        await sleepMs(200)
        let cluster = c.root.cluster
        await shoot(cluster, cluster.bounds, "titlebar-\(suffix).png")
        guard let tab = c.openBrowserTab(), let b = browser(tab), let web = b.webView else { return 1 }
        // (The shot's own light or dark, not the test terminal's background.)
        b.browserView.appearance = nil
        web.loadHTMLString(page, baseURL: nil)
        _ = await waitFor(10) { b.title == "Release notes" && !web.isLoading }
        c.refreshPaneChrome()
        await sleepMs(500)
        await shoot(tab.view, tab.view.bounds, "browser-\(suffix).png", web: web)
        b.load(URL(string: "file:///etc/passwd")!)
        await sleepMs(200)
        await shoot(tab.view, tab.view.bounds, "error-\(suffix).png")
        c.closePane(tab)
    }
    NSApp.appearance = nil
    c.shutdown()
    return ok ? 0 : 1
}
