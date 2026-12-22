import AppKit
import Network
@preconcurrency import WebKit
@testable import BrattyUI

// `bratty-apptest --webext`: browser extensions, with a generated extension and a loopback server.
// No window, no dialog (every consent is answered here).

/// Serves one page to every request, on 127.0.0.1 only.
private final class PageServer: @unchecked Sendable {
    private let listener: NWListener

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async -> UInt16 {
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { _, _, _, _ in
                let body = "<html><head><title>page</title></head><body>hello</body></html>"
                let reply = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\n"
                    + "Connection: close\r\n\r\n" + body
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .global())
        for _ in 0..<200 {
            if let port = listener.port?.rawValue, port != 0 { return port }
            await sleepMs(10)
        }
        return 0
    }

    func stop() { listener.cancel() }
}

private let manifest = """
{ "manifest_version": 3, "name": "Marker", "version": "1.2", "description": "test",
  "permissions": ["storage", "nativeMessaging"], "optional_permissions": ["cookies"],
  "action": { "default_title": "Mark" },
  "content_scripts": [ { "matches": ["http://127.0.0.1/*"], "js": ["mark.js"], "run_at": "document_end" } ] }
"""

private let script = "document.documentElement.setAttribute('data-bratty', 'marked');"

private func write(_ files: [String: String], to folder: URL) {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, text) in files {
        try? Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }
}

/// Zip `names` inside `folder` (`-y` stores symlinks as symlinks).
private func zip(_ names: [String], in folder: URL, to archive: URL) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    p.currentDirectoryURL = folder
    p.arguments = ["-q", "-r", "-y", archive.path] + names
    // No waitUntilExit: after an await it can spin a run loop that never hears of the exit.
    let done = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in done.signal() }
    guard (try? p.run()) != nil else { return }
    if done.wait(timeout: .now() + 30) == .timedOut { kill(p.processIdentifier, SIGKILL) }
}

/// Run `op` for at most `seconds`: its error text, "ok", "cancelled" or "no return". Unstructured, so a
/// call that never comes back fails the check instead of hanging the run.
@MainActor
private func within(_ seconds: Double, _ op: @escaping @Sendable () async throws -> Void) async -> String {
    var result: String?
    Task { @MainActor in
        result = await Task.detached { () -> String in
            do { try await op(); return "ok" } catch is CancellationError { return "cancelled" } catch {
                return error.localizedDescription
            }
        }.value
    }
    let end = Date().addingTimeInterval(seconds)
    while result == nil, Date() < end { await sleepMs(10) }
    return result ?? "no return"
}

/// `unzip` returns every time, and is killed on cancel and at its time limit.
@MainActor
private func checkUnzip(_ r: Report, in base: URL) async {
    let fm = FileManager.default
    let tiny = base.appendingPathComponent("tiny")
    write(["a": "a"], to: tiny)
    let tinyZip = base.appendingPathComponent("tiny.zip")
    zip(["a"], in: tiny, to: tinyZip)
    let out = base.appendingPathComponent("repeat")
    // unzip -d makes only the last folder of the path: the parent has to be there.
    try? fm.createDirectory(at: out, withIntermediateDirectories: true)
    var count = 0
    var failure = ""
    let loop = Task { @MainActor in
        while count < 200, !Task.isCancelled {
            let folder = out.appendingPathComponent("\(count)")
            do { try await WebExtensions.unzip(tinyZip, into: folder) } catch {
                failure = error.localizedDescription
                return
            }
            guard (try? Data(contentsOf: folder.appendingPathComponent("a"))) == Data("a".utf8) else {
                failure = "unzip \(count) left no file"
                return
            }
            count += 1
        }
    }
    let end = Date().addingTimeInterval(15)
    while count < 200, failure.isEmpty, Date() < end { await sleepMs(10) }
    loop.cancel()
    r.check("200 unzips in a row all return", count == 200, "\(count) returned \(failure)")

    let junk = base.appendingPathComponent("junk.zip")
    write(["junk.zip": "not a zip"], to: base)
    let broken = await within(5) { try await WebExtensions.unzip(junk, into: base.appendingPathComponent("junk")) }
    r.check("a failed unzip says its exit status", broken.contains("exit status 9"), broken)

    // unzip blocks opening a pipe nobody writes to: it only ends if it is killed.
    let stuck = base.appendingPathComponent("stuck.zip")
    guard mkfifo(stuck.path, 0o600) == 0 else { r.check("mkfifo", false); return }
    let late = base.appendingPathComponent("late")
    try? fm.createDirectory(at: late, withIntermediateDirectories: true)
    let timedOut = await within(5) { try await WebExtensions.unzip(stuck, into: late, timeout: .seconds(1)) }
    r.check("an unzip over its time limit is killed and says so",
            timedOut.contains("took too long") && !fm.fileExists(atPath: late.path), timedOut)

    try? fm.createDirectory(at: late, withIntermediateDirectories: true)
    let cancelled = await within(5) {
        let task = Task { try await WebExtensions.unzip(stuck, into: late) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        try await task.value
    }
    r.check("cancelling kills unzip", cancelled == "cancelled" && !fm.fileExists(atPath: late.path), cancelled)
}

@MainActor
private func mark(_ extensions: WebExtensions, _ store: WKWebsiteDataStore, _ url: URL, wait: Int) async -> String {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = store
    extensions.attach(to: configuration)
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
    extensions.tabOpened(web)
    defer { extensions.tabClosed(web) }
    web.load(URLRequest(url: url))
    var value = "not loaded"
    for _ in 0..<(wait / 50) {
        await sleepMs(50)
        let js = "document.body ? (document.documentElement.getAttribute('data-bratty') || 'unmarked') : 'not loaded'"
        value = (try? await web.evaluateJavaScript(js)) as? String ?? value
        if value == "marked" { break }
    }
    return value
}

@MainActor
func runWebExtensions() async -> Int32 {
    let r = Report()
    r.section = "webext"
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("bratty-webext-\(UUID().uuidString)")
    let state = base.appendingPathComponent("state")
    let source = base.appendingPathComponent("source")
    write(["manifest.json": manifest, "mark.js": script], to: source)
    let suite = "io.github.w159.brattytest.webext.\(getpid())"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? fm.removeItem(at: base)
    }
    guard let server = try? PageServer() else { r.check("test server", false); return 1 }
    defer { server.stop() }
    let port = await server.start()
    let url = URL(string: "http://127.0.0.1:\(port)/")!
    r.check("test server listens", port != 0)

    let store = WKWebsiteDataStore.nonPersistent()
    let x = WebExtensions(stateDir: state, defaults: defaults, dataStore: store)
    var questions: [WebExtensions.Question] = []
    var answer = false
    x.ask = { questions.append($0); return answer }

    // Off by default.
    let off = WKWebViewConfiguration()
    x.attach(to: off)
    r.check("off by default", !x.isEnabled && off.webExtensionController == nil)

    // Consent.
    let refusedInstall = try? await x.install(from: source)
    r.check("saying no installs nothing", refusedInstall == nil && x.records.isEmpty
            && ((try? fm.contentsOfDirectory(atPath: x.directory.path)) ?? []).isEmpty)
    let q = questions.last
    r.check("consent shows name, permissions and sites",
            q?.title.contains("Marker") == true && q?.detail.contains("storage") == true
            && q?.detail.contains("127.0.0.1") == true, q?.detail ?? "nil")
    let alert = WebExtensions.alert(WebExtensions.Question(title: "t", detail: "d", allow: "Allow", deny: "Don't Allow"))
    r.check("the dialog's default button refuses",
            alert.buttons.first?.title == "Don't Allow" && alert.buttons.first?.keyEquivalent == "\r"
            && alert.buttons.last?.keyEquivalent == "")

    answer = true
    var record: WebExtensions.Record?
    do { record = try await x.install(from: source) } catch { r.check("install", false, error.localizedDescription) }
    guard let record else { r.check("installed", false); return 1 }
    let copy = x.copy(of: record.id)
    r.check("installed as a copy in the state directory",
            copy.path.hasPrefix(state.path) && fm.fileExists(atPath: copy.appendingPathComponent("mark.js").path))
    r.check("native messaging is not granted", !record.permissions.contains("nativeMessaging"))
    r.check("nothing loads while off", x.contexts.isEmpty)
    let unmarked = await mark(x, store, url, wait: 1500)
    r.check("off: the page is not touched", unmarked == "unmarked", unmarked)

    x.setEnabled(true)
    await x.ready()
    r.check("switch is kept in defaults", defaults.bool(forKey: "webExtensions"))
    r.check("loads when on", x.contexts[record.id] != nil, x.loadErrors[record.id] ?? "")
    let marked = await mark(x, store, url, wait: 10000)
    r.check("content script marks the served page", marked == "marked", marked)

    // Run-time permissions.
    if let context = x.contexts[record.id] {
        let cookies = WKWebExtension.Permission.cookies
        r.check("optional permission is not granted", !context.hasPermission(cookies))
        r.check("native messaging is denied", !context.hasPermission(.nativeMessaging))
        answer = false
        var granted: Set<WKWebExtension.Permission>?
        x.webExtensionController(x.controller, promptForPermissions: [cookies], in: nil, for: context) { set, _ in granted = set }
        r.check("permission denied by default", granted == [] && x.records.first?.permissions.contains("cookies") == false)
        answer = true
        x.webExtensionController(x.controller, promptForPermissions: [cookies], in: nil, for: context) { set, _ in granted = set }
        r.check("a yes grants and is listed", granted == [cookies] && x.records.first?.permissions.contains("cookies") == true)
    }
    for name in [
        "webExtensionController:openWindowsForExtensionContext:",
        "webExtensionController:focusedWindowForExtensionContext:",
        "webExtensionController:promptForPermissions:inTab:forExtensionContext:completionHandler:",
        "webExtensionController:promptForPermissionMatchPatterns:inTab:forExtensionContext:completionHandler:",
        "webExtensionController:promptForPermissionToAccessURLs:inTab:forExtensionContext:completionHandler:",
        "webExtensionController:presentPopupForAction:forExtensionContext:completionHandler:",
        "webExtensionController:sendMessage:toApplicationWithIdentifier:forExtensionContext:replyHandler:",
        "webExtensionController:connectUsingMessagePort:forExtensionContext:completionHandler:",
    ] {
        r.check("WebKit can call \(name)", x.responds(to: NSSelectorFromString(name)))
    }

    // Toolbar menu.
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = store
    x.attach(to: configuration)
    let web = WKWebView(frame: .zero, configuration: configuration)
    x.tabOpened(web)
    let titles = x.toolbarMenu(for: web)?.items.map(\.title)
    r.check("toolbar menu lists the action", titles == ["Mark"], "\(titles ?? [])")
    x.setEnabled(false)
    r.check("switching off with a tab open says to reload", x.reloadNotice == WebExtensions.reloadText)
    x.setEnabled(true)
    await x.ready()
    r.check("switching on again drops the notice", x.reloadNotice == nil)
    x.tabClosed(web)
    r.check("no menu for a closed tab", x.toolbarMenu(for: web) == nil)

    // Refusals. `answer` stays true: nothing below may get as far as keeping a copy.
    func refused(_ name: String, _ from: URL, saying: String) async {
        do {
            _ = try await x.install(from: from)
            r.check(name, false, "installed")
        } catch {
            r.check(name, error.localizedDescription.contains(saying), error.localizedDescription)
        }
    }
    let bad = base.appendingPathComponent("bad")
    write(["manifest.json": "{ not json"], to: bad)
    await refused("bad manifest refused", bad, saying: "manifest")

    let linked = base.appendingPathComponent("linked")
    write(["manifest.json": manifest, "mark.js": script], to: linked)
    try? fm.createSymbolicLink(atPath: linked.appendingPathComponent("out").path, withDestinationPath: "/etc/hosts")
    await refused("symlink in a folder refused", linked, saying: "Symlinks")
    let linkedZip = base.appendingPathComponent("linked.zip")
    zip(["manifest.json", "mark.js", "out"], in: linked, to: linkedZip)
    await refused("symlink in a zip refused", linkedZip, saying: "symlink")

    let inner = base.appendingPathComponent("escape/inner")
    write(["manifest.json": manifest, "mark.js": script], to: inner)
    write(["evil.txt": "x"], to: base.appendingPathComponent("escape"))
    let escapeZip = base.appendingPathComponent("escape.zip")
    zip(["manifest.json", "mark.js", "../evil.txt"], in: inner, to: escapeZip)
    await refused("path escape in a zip refused", escapeZip, saying: "leaves its folder")

    let crx = base.appendingPathComponent("a.crx")
    try? Data("Cr24".utf8).write(to: crx)
    await refused(".crx refused with advice", crx, saying: "Unzip")
    r.check("refusals leave only the one install",
            x.records.count == 1
            && Set((try? fm.contentsOfDirectory(atPath: x.directory.path)) ?? []) == [record.id, "index.json"])

    // The unpacked bytes are capped, whatever the zip claims.
    let big = base.appendingPathComponent("big")
    write(["zeros": String(repeating: "0", count: 4 << 20)], to: big)
    let bigZip = base.appendingPathComponent("big.zip")
    zip(["zeros"], in: big, to: bigZip)
    let unpacked = base.appendingPathComponent("unpacked")
    try? fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
    do {
        try await WebExtensions.unzip(bigZip, into: unpacked, limit: 1 << 20)
        r.check("unpacking over the limit is refused", false, "unpacked")
    } catch {
        r.check("unpacking over the limit is refused", error.localizedDescription.contains("too large"),
                error.localizedDescription)
    }
    r.check("and what was unpacked is deleted", !fm.fileExists(atPath: unpacked.path))
    print("step  [webext] unzip repeats, time limit, cancel")
    await checkUnzip(r, in: base)

    let good = base.appendingPathComponent("good.zip")
    // Step lines: this phase has hung somewhere below, so the last one printed names the call.
    print("step  [webext] zip the folder")
    zip(["source"], in: base, to: good)
    print("step  [webext] install the zip")
    let zipped = try? await x.install(from: good)
    r.check("a zipped folder installs", zipped?.name == "Marker")
    print("step  [webext] remove the zipped install")
    if let zipped { try? await x.remove(id: zipped.id) }
    print("step  [webext] load at the next start")

    let again = WebExtensions(stateDir: state, defaults: defaults, dataStore: .nonPersistent())
    await again.ready()
    r.check("kept and loaded at the next start", again.records.map(\.id) == [record.id] && again.contexts.count == 1)
    again.setEnabled(false, id: record.id)
    await again.ready()
    r.check("one extension can be turned off", again.contexts.isEmpty)

    do { try await x.remove(id: record.id) } catch { r.check("remove", false, error.localizedDescription) }
    r.check("removal deletes the copy", !fm.fileExists(atPath: copy.path) && x.records.isEmpty && x.contexts.isEmpty)

    print("\nwebext: \(r.passed) passed, \(r.failed) failed")
    return r.failed == 0 ? 0 : 1
}
