import AppKit
import LmuxTerminal
@testable import LmuxUI

// `lmux-apptest --ssh-editor`: the remote file editor tab against an in-memory file system, and
// `--editor-shots <dir>`: its PNGs (2x). No ssh, no sheet, the window is never ordered front.

/// Remote files with their bytes.
private final class EditorFS: RemoteFileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: (data: Data, modified: Date)] = [:]
    private var failPut = false
    private var holdPut = false
    private var held = false

    /// An upload in flight: `put` waits while this is on.
    func holdUploads(_ on: Bool) { lock.withLock { holdPut = on; if !on { held = false } } }
    var uploadHeld: Bool { lock.withLock { held } }

    var displayName: String { "me@fake" }
    func set(_ name: String, _ data: Data, age: TimeInterval = 3600) {
        lock.withLock { files["/home/me/\(name)"] = (data, Date(timeIntervalSinceNow: -age)) }
    }
    func set(_ name: String, _ text: String, age: TimeInterval = 3600) { set(name, Data(text.utf8), age: age) }
    func data(_ name: String) -> Data? { lock.withLock { files["/home/me/\(name)"]?.data } }
    func delete(_ name: String) { lock.withLock { files["/home/me/\(name)"] = nil } }
    func failUploads(_ on: Bool) { lock.withLock { failPut = on } }

    func home() async throws -> String { "/home/me" }
    func list(_ path: String) async throws -> [RemoteEntry] {
        lock.withLock {
            files.filter { ($0.key as NSString).deletingLastPathComponent == path }.map {
                RemoteEntry(name: ($0.key as NSString).lastPathComponent, isDirectory: false, isSymlink: false,
                            size: Int64($0.value.data.count), modified: $0.value.modified, permissions: "-rw-r--r--")
            }.sorted { $0.name < $1.name }
        }
    }
    func download(_ remotePath: String, to localURL: URL) async throws {
        guard let data = lock.withLock({ files[remotePath]?.data }) else { throw RemoteFSError.failed("No such file") }
        try data.write(to: localURL)
    }
    func put(_ localURL: URL, toPath path: String) async throws {
        let data = try Data(contentsOf: localURL)
        while lock.withLock({ held = holdPut; return holdPut }) { try await Task.sleep(nanoseconds: 5_000_000) }
        try lock.withLock {
            if failPut { throw RemoteFSError.failed("Connection reset") }
            files[path] = (data, Date())
        }
    }
    func setPermissions(_ permissions: String, of path: String) async throws {}
    func makeDirectory(_ path: String) async throws {}
    func rename(_ path: String, to newPath: String) async throws { lock.withLock { files[newPath] = files.removeValue(forKey: path) } }
    func renameNew(_ path: String, to newPath: String) async throws { try await rename(path, to: newPath) }
    func remove(_ entry: RemoteEntry, in directory: String) async throws { delete(entry.name) }
}

@MainActor
private func editor(_ pane: Pane?) -> RemoteEditor? { pane?.content as? RemoteEditor }

/// Open `name` and wait until it is loaded or refused.
@MainActor
private func open(_ c: LmuxController, _ fs: EditorFS, _ name: String) async -> (Pane, RemoteEditor)? {
    c.openRemoteFile(fs, path: "/home/me/\(name)")
    guard let tab = c.contentPanes.first(where: { editor($0)?.name == name }), let e = editor(tab) else { return nil }
    _ = await waitFor { e.state != .loading }
    return (tab, e)
}

@MainActor
private func save(_ e: RemoteEditor) async -> Bool {
    var result: Bool?
    e.save { result = $0 }
    _ = await waitFor { result != nil }
    return result == true
}

@MainActor
private func type(_ e: RemoteEditor, _ text: String) {
    e.textView.insertText(text, replacementRange: NSRange(location: 0, length: 0))
}

@MainActor
func runSSHEditor() async -> Int32 {
    let r = Report()
    let fm = FileManager.default
    // What a crash would have left.
    let stale = paths.stateDir.appendingPathComponent("edit/stale")
    try? fm.createDirectory(at: stale, withIntermediateDirectories: true)
    try? Data("secret".utf8).write(to: stale.appendingPathComponent("old.txt"))
    let c = makeController()
    r.section = "ssh-editor"
    r.check("stale temp copies are removed at launch", !fm.fileExists(atPath: stale.path))

    let ws = c.model.selected!
    let terminal = ws.focusedPane!
    _ = await sinks.waitReady(terminal.id)
    let fs = EditorFS()
    let script = "#!/bin/sh\r\necho one\r\necho two"  // CRLF, no trailing newline
    fs.set("deploy.sh", script)

    // Opening, from the panel: double-click and the context menu's Edit.
    c.remoteFilesProvider = { p in p === terminal ? RemoteFilesTarget(key: AnyHashable("fake"), makeFileSystem: { fs }) : nil }
    await cmd("f", option: true, window: c.window)
    guard let panel = c.remoteFilesPanel else { r.check("the panel shows", false); return finish(r, c) }
    func node() -> RemoteNode? {
        var found: RemoteNode?
        panel.forEachNode { if $0.kind == .entry && $0.entry.name == "deploy.sh" { found = $0 } }
        return found
    }
    _ = await waitFor { node() != nil }
    guard let file = node() else { r.check("the panel lists the file", false); return finish(r, c) }
    panel.open(file)
    _ = await waitFor { editor(c.contentPanes.first)?.state == .loaded }
    guard let tab = c.contentPanes.first, let e = editor(tab) else { r.check("double-click opens an editor tab", false); return finish(r, c) }
    r.check("double-click opens one editor tab, selected", c.contentPanes.count == 1 && ws.focusedPane === tab
            && ws.root.find(tab) === ws.root.find(terminal))
    r.check("…titled by the file, tooltip host:path", tab.headerTitle == "deploy.sh" && e.toolTip == "me@fake:/home/me/deploy.sh",
            "\(tab.headerTitle) \(e.toolTip)")
    r.check("…without a terminal behind it", tab.surface.surface == nil && tab.surface.foregroundPID == 0)
    r.check("the text is the remote file", e.textView.string == "#!/bin/sh\necho one\necho two", e.textView.string.debugDescription)
    r.check("selecting the editor tab gives its text the keyboard", c.window.firstResponder === e.textView,
            "\(String(describing: c.window.firstResponder))")
    c.selectTab(terminal)
    r.check("…the terminal tab gives it back", c.window.firstResponder === terminal.surface)
    let menu = NSMenu()
    menu.autoenablesItems = false
    panel.populate(menu, clickedRow: panel.outline.row(forItem: file))
    let edit = menu.items.first
    r.check("the context menu starts with Edit", edit?.title == "Edit" && edit?.isEnabled == true, edit?.title ?? "")
    if let edit, let action = edit.action { NSApp.sendAction(action, to: edit.target, from: edit) }
    r.check("…which selects the tab already open", c.contentPanes.count == 1 && ws.focusedPane === tab)
    r.check("the panel stays on the session", !panel.isHidden)

    // Temp files.
    func mode(_ url: URL) -> Int { ((try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int) ?? -1 }
    let temp = e.temporaryDirectory
    r.check("the temp copy is private", mode(temp.deletingLastPathComponent()) == 0o700 && mode(temp) == 0o700
            && mode(temp.appendingPathComponent("deploy.sh")) == 0o600,
            "\(mode(temp.deletingLastPathComponent())) \(mode(temp)) \(mode(temp.appendingPathComponent("deploy.sh")))")

    // Out of everything that is about terminals.
    let listed = (c.handleControl(["cmd": "list"])["workspaces"] as? [[String: Any]])?.first?["panes"] as? [[String: Any]]
    r.check("lmux list leaves the editor out", listed?.compactMap { $0["id"] as? String } == [terminal.id] && listed?.first?["tabs"] as? Int == 1,
            "\(listed ?? [])")
    let saved = c.snapshotLayout().workspaces.first?.root
    r.check("the saved layout leaves it out", saved?.pane?.id == terminal.id && saved?.tabs == nil
            && c.snapshotLayout().workspaces.first?.focusedPane == nil)
    r.check("the activity tick reads terminals only", ws.terminalPanes.map(\.id) == [terminal.id] && ws.primary === terminal)
    r.check("…and the quit confirmation", !c.panesNeedingQuitConfirmation.contains { $0 === tab })

    // Typing and saving.
    c.selectTab(tab)
    type(e, "x")
    r.check("typing marks it dirty, the title gets the dot", e.hasUnsavedChanges && tab.headerTitle == "• deploy.sh", tab.headerTitle)
    await sleepMs(100)  // the undo group closes at the end of the event
    e.textView.breakUndoCoalescing()
    e.textView.undoManager?.undo()
    r.check("…undo back to the saved text is clean", !e.textView.string.hasPrefix("x") && !e.hasUnsavedChanges,
            "\(e.textView.string.prefix(8).debugDescription) dirty=\(e.hasUnsavedChanges) manager=\(e.textView.undoManager != nil) can=\(e.textView.undoManager?.canRedo == true)")
    type(e, "# v2\n")
    await cmd("s", window: c.window)
    _ = await waitFor { !e.hasUnsavedChanges }
    r.check("⌘S writes the exact bytes: CRLF, no trailing newline", fs.data("deploy.sh") == Data(("# v2\r\n" + script).utf8),
            String(decoding: fs.data("deploy.sh") ?? Data(), as: UTF8.self).debugDescription)
    r.check("…and the dot goes", tab.headerTitle == "deploy.sh")

    // A failed upload.
    let before = fs.data("deploy.sh")
    fs.failUploads(true)
    type(e, "y")
    var ok = await save(e)
    r.check("a failed upload keeps the text dirty and the file as it was", !ok && e.hasUnsavedChanges
            && fs.data("deploy.sh") == before && e.errorText?.contains("Connection reset") == true, e.errorText ?? "")
    fs.failUploads(false)

    // Changed on the server.
    var asked = 0, answer = EditorConflict.cancel
    e.resolveConflict = { asked += 1; $0(answer) }
    fs.set("deploy.sh", "theirs\n", age: 10)
    ok = await save(e)
    r.check("a remote change asks; Cancel writes nothing", asked == 1 && !ok && e.hasUnsavedChanges
            && fs.data("deploy.sh") == Data("theirs\n".utf8))
    answer = .overwrite
    ok = await save(e)
    r.check("…Overwrite writes mine", asked == 2 && ok && !e.hasUnsavedChanges
            && fs.data("deploy.sh")?.starts(with: Data("y".utf8)) == true)
    fs.set("deploy.sh", "theirs again\n", age: 20)
    type(e, "z")
    answer = .reload
    _ = await save(e)
    _ = await waitFor { e.state == .loaded }
    r.check("…Reload takes theirs", asked == 3 && e.textView.string == "theirs again\n" && !e.hasUnsavedChanges
            && fs.data("deploy.sh") == Data("theirs again\n".utf8), e.textView.string.debugDescription)

    // Gone on the server.
    var goneAnswer = false, goneAsked = 0
    e.confirmGone = { goneAsked += 1; $0(goneAnswer) }
    fs.delete("deploy.sh")
    type(e, "q")
    ok = await save(e)
    r.check("a deleted file asks; Cancel writes nothing", goneAsked == 1 && !ok && fs.data("deploy.sh") == nil)
    goneAnswer = true
    ok = await save(e)
    r.check("…Save Anyway writes it", ok && fs.data("deploy.sh") == Data("qtheirs again\n".utf8))

    // Unsaved: quit, workspace close, tab close.
    type(e, "w")
    var names: [String] = []
    c.confirmDirtyEditors = { names = $0; $1(false) }
    r.check("quit with a dirty editor asks, naming it; keeping cancels the quit",
            c.shouldTerminate() == .terminateCancel && names == ["• deploy.sh"], "\(names)")
    names = []
    c.requestCloseWorkspaces([ws])
    r.check("closing its workspace asks too", names == ["• deploy.sh"] && c.model.workspaces.contains { $0 === ws }
            && c.contentPanes.count == 1)
    var choice = EditorCloseChoice.cancel, closeAsked = 0
    e.confirmClose = { closeAsked += 1; $0(choice) }
    c.requestCloseTab(tab)
    r.check("closing a dirty tab asks; Cancel keeps it", closeAsked == 1 && c.contentPanes.count == 1 && e.hasUnsavedChanges)
    fs.failUploads(true)
    choice = .save
    c.requestCloseTab(tab)
    _ = await waitFor { !e.saving }
    r.check("…Save that fails keeps it", c.contentPanes.count == 1 && e.hasUnsavedChanges && e.textView.isEditable)
    fs.failUploads(false)
    c.requestCloseTab(tab)
    _ = await waitFor { c.contentPanes.isEmpty }
    r.check("…Save writes and closes", c.contentPanes.isEmpty && fs.data("deploy.sh") == Data("wqtheirs again\n".utf8))
    r.check("…the temp copy is deleted", !fm.fileExists(atPath: temp.path))
    r.check("…the terminal has the keyboard again", c.window.firstResponder === terminal.surface)
    if let (tab2, e2) = await open(c, fs, "deploy.sh") {
        type(e2, "n")
        e2.confirmClose = { $0(.discard) }
        c.requestCloseTab(tab2)
        r.check("…Discard closes without writing", c.contentPanes.isEmpty && fs.data("deploy.sh") == Data("wqtheirs again\n".utf8))
    } else { r.check("the file opens again", false) }

    // Refused files.
    var big = Data(count: RemoteEditor.maxBytes + 1)
    big.withUnsafeMutableBytes { _ = memset($0.baseAddress!, 97, $0.count) }
    fs.set("big.log", big)
    fs.set("latin1.txt", Data([0x63, 0x61, 0x66, 0xE9]))
    fs.set("nul.bin", Data([0x61, 0x00, 0x62]))
    for (name, why) in [("big.log", "too large"), ("latin1.txt", "UTF-8"), ("nul.bin", "UTF-8")] {
        guard let (tab, e) = await open(c, fs, name) else { r.check("\(name) opens a tab", false); continue }
        var refused = ""
        if case .refused(let m) = e.state { refused = m }
        r.check("\(name) is refused, no text shown", refused.contains(why) && e.textView.string.isEmpty, "\(e.state)")
        c.requestCloseTab(tab)
    }
    r.check("…and they close without asking", c.contentPanes.isEmpty)

    // Line endings and the final newline: the saved bytes are what the buffer shows, in the file's style.
    /// Open `original`, insert `text` over `range` (default: at the start), save; the bytes and the notice on load.
    func eolSaved(_ original: String, _ text: String, over range: NSRange? = nil) async -> (bytes: String, notice: String) {
        fs.set("eol.txt", original)
        guard let (tab, e) = await open(c, fs, "eol.txt") else { return ("", "") }
        let notice = e.notice
        e.textView.insertText(text, replacementRange: range ?? NSRange(location: 0, length: 0))
        _ = await save(e)
        e.confirmClose = { $0(.discard) }
        c.requestCloseTab(tab)
        return (String(decoding: fs.data("eol.txt") ?? Data(), as: UTF8.self), notice)
    }
    var got = await eolSaved("a\r\nb\r\n", "x\r\ny\rz\n")
    r.check("pasted CRLF, CR and LF are one break each in a CRLF file", got.bytes == "x\r\ny\r\nz\r\na\r\nb\r\n", got.bytes.debugDescription)
    got = await eolSaved("a\nb\n", "x\r\ny\r")
    r.check("…and in an LF file", got.bytes == "x\ny\na\nb\n", got.bytes.debugDescription)
    r.check("a file with one style shows no notice", got.notice.isEmpty, got.notice)
    got = await eolSaved("a\nb\nc\r\nd\n", "x")
    r.check("mixed endings, mostly LF, save as LF and say so", got.bytes == "xa\nb\nc\nd\n" && got.notice.hasSuffix("saved as LF."),
            "\(got.bytes.debugDescription) \(got.notice.debugDescription)")
    got = await eolSaved("a\r\nb\r\nc\n", "x")
    r.check("…mostly CRLF, as CRLF", got.bytes == "xa\r\nb\r\nc\r\n" && got.notice.hasSuffix("saved as CRLF."),
            "\(got.bytes.debugDescription) \(got.notice.debugDescription)")
    got = await eolSaved("a\r\nb\n", "x")
    r.check("…a tie, as LF", got.bytes == "xa\nb\n" && got.notice.hasSuffix("saved as LF."),
            "\(got.bytes.debugDescription) \(got.notice.debugDescription)")
    got = await eolSaved("a\rb\r", "x")
    r.check("a CR-only file stays CR", got.bytes == "xa\rb\r" && got.notice.isEmpty, got.bytes.debugDescription)
    got = await eolSaved("one", "\n", over: NSRange(location: 3, length: 0))
    r.check("an added final newline is saved", got.bytes == "one\n", got.bytes.debugDescription)
    got = await eolSaved("one\r\n", "", over: NSRange(location: 3, length: 1))
    r.check("a removed final newline stays removed", got.bytes == "one", got.bytes.debugDescription)

    // Close with Save while the upload is in flight.
    fs.set("slow.txt", "s")
    if let (tab, e) = await open(c, fs, "slow.txt") {
        type(e, "1")
        e.confirmClose = { $0(.save) }
        fs.holdUploads(true)
        c.requestCloseTab(tab)
        _ = await waitFor { fs.uploadHeld }
        type(e, "2")
        r.check("the text is locked while a closing save uploads", !e.textView.isEditable && e.textView.string == "1s",
                "editable=\(e.textView.isEditable) \(e.textView.string.debugDescription)")
        // A change that gets in anyway (not through the keyboard).
        e.textView.string = "late"
        e.textDidChange(Notification(name: NSText.didChangeNotification))
        fs.holdUploads(false)
        _ = await waitFor { !e.saving }
        r.check("…a buffer that differs from the upload keeps the tab, editable again",
                c.contentPanes.count == 1 && e.hasUnsavedChanges && e.textView.isEditable && e.textView.string == "late",
                "tabs=\(c.contentPanes.count) dirty=\(e.hasUnsavedChanges) editable=\(e.textView.isEditable)")
        e.confirmClose = { $0(.discard) }
        c.requestCloseTab(tab)
    } else { r.check("slow.txt opens", false) }

    // Markdown.
    let md = """
    # Title

    Text with **bold** and [a link](https://example.com) and [bad](javascript:alert(1)).

    - first
    - second

    ```
    let x = 1
    ```

    ![a diagram](https://example.com/never.png)

    | A | B |
    |---|---|
    | 1 | 2 |
    """
    let shown = MarkdownPreview.render(md, size: 13, color: .textColor)
    let text = shown.string as NSString
    func attribute(_ key: NSAttributedString.Key, at part: String) -> Any? {
        let at = text.range(of: part)
        return at.location == NSNotFound ? nil : shown.attribute(key, at: at.location, effectiveRange: nil)
    }
    let heading = attribute(.font, at: "Title") as? NSFont
    r.check("markdown: a heading is larger and bold", (heading?.pointSize ?? 0) > 20
            && heading?.fontDescriptor.symbolicTraits.contains(.bold) == true, "\(String(describing: heading))")
    r.check("…list items have markers and indentation", text.contains("•\tfirst") && text.contains("•\tsecond")
            && ((attribute(.paragraphStyle, at: "first") as? NSParagraphStyle)?.headIndent ?? 0) > 0, shown.string)
    r.check("…a fenced block is monospaced", (attribute(.font, at: "let x") as? NSFont)?.isFixedPitch == true)
    r.check("…a link carries its URL", (attribute(.link, at: "a link") as? URL)?.absoluteString == "https://example.com")
    r.check("…a javascript: link is not clickable", text.contains("bad") && attribute(.link, at: "bad") == nil)
    r.check("…an image is its alt text, nothing attached", text.contains("[a diagram]") && !shown.containsAttachments)
    r.check("…a table is aligned monospaced columns", text.contains("A  │  B") && text.contains("1  │  2"), shown.string)
    fs.set("notes.md", "# Notes\n")
    if let (_, m) = await open(c, fs, "notes.md") {
        m.setMode(.split)
        type(m, "## Added\n\n")
        let updated = await waitFor { m.preview.string.contains("Added") && !m.preview.string.contains("##") }
        r.check("the preview follows the typing", updated, m.preview.string.debugDescription)
    } else { r.check("a markdown file opens", false) }

    // A workspace with nothing but an editor tab.
    c.newWorkspace()
    let only = c.model.selected!
    let shell = only.focusedPane!
    if let (tab, _) = await open(c, fs, "deploy.sh") {
        c.closePane(shell)
        let layout = c.snapshotLayout()
        r.check("a workspace with only an editor tab is left out of the layout, the rest stays",
                only.panes.count == 1 && only.panes.first === tab && !layout.workspaces.contains { $0.id == only.id }
                && layout.workspaces.count == c.model.workspaces.count - 1, "\(layout.workspaces.count)")
    } else { r.check("the file opens in a new workspace", false) }

    return finish(r, c)
}

@MainActor
func runEditorShots(_ dir: URL) async -> Int32 {
    let c = makeController()
    defer { c.shutdown() }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let ws = c.model.selected!
    let terminal = ws.focusedPane!
    _ = await sinks.waitReady(terminal.id)
    let fs = EditorFS()
    let lines = ["#!/bin/sh", "set -eu", "", "APP=/srv/app", "BRANCH=${1:-main}", ""]
        + (1 ... 24).map { "echo \"step \($0): deploying $BRANCH to $APP\"" }
    fs.set("deploy.sh", lines.joined(separator: "\n") + "\n")
    fs.set("README.md", """
    # Deploy notes

    Run **deploy.sh** from the *build host*. See [the runbook](https://example.com/runbook).

    ## Steps

    1. Pull the branch
    2. Run the script
       - with `--dry-run` first

    ```
    ./deploy.sh main
    ```

    > Never deploy on a Friday.

    | Host | Role | Port |
    |---|---|---|
    | web-1 | app | 8080 |
    | db-1 | postgres | 5432 |
    """)
    fs.set("big.log", Data(repeating: 97, count: RemoteEditor.maxBytes + 1))

    var ok = true
    func shoot(_ pane: Pane, _ name: String) {
        let view: NSView = pane.view
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        view.display()
        let size = view.bounds.size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        view.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: rep) }
        let out = dir.appendingPathComponent(name)
        do { try rep.representation(using: .png, properties: [:])!.write(to: out); print("wrote \(out.path)") }
        catch { print("FAIL  [editor-shots] \(error)"); ok = false }
    }
    for dark in [true, false] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let suffix = dark ? "dark" : "light"
        // The editor takes its colors from the pane's terminal background.
        let background = NSColor(white: dark ? 0.11 : 0.98, alpha: 1)
        for name in ["deploy.sh", "README.md", "big.log"] {
            c.selectTab(terminal)
            let e = RemoteEditor(fileSystem: fs, path: "/home/me/\(name)", stateDir: paths.stateDir,
                                 font: .monospacedSystemFont(ofSize: 13, weight: .regular), background: background)
            guard let tab = c.openContentTab(e, in: terminal) else { ok = false; continue }
            e.onChange = { c.refreshPaneChrome() }
            e.load()
            _ = await waitFor { e.state != .loading }
            if name == "README.md" {
                e.setMode(.split)
                type(e, "Draft.\n\n")
                await sleepMs(400)
            }
            c.refreshPaneChrome()
            await sleepMs(100)
            shoot(tab, "\(name.replacingOccurrences(of: ".", with: "-"))-\(suffix).png")
            if name == "deploy.sh" {
                type(e, "# edited\n")
                c.refreshPaneChrome()
                await sleepMs(100)
                shoot(tab, "unsaved-\(suffix).png")
            }
            c.closePane(tab)
        }
    }
    NSApp.appearance = nil
    return ok ? 0 : 1
}
