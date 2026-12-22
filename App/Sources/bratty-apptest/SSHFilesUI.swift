import AppKit
import BrattyTerminal
@testable import BrattyUI

// `bratty-apptest --ssh-files-ui`: the remote file panel against an in-memory file system. No ssh,
// no sheet, no Finder; "Downloads" is a temp folder.

/// A remote tree in memory that records every call.
final class FakeRemoteFS: RemoteFileSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var tree: [String: [RemoteEntry]] = [:]
    private var log: [String] = []
    private var listFailures: [String: RemoteFSError] = [:]
    private var downloadMode = ""

    var displayName: String { "me@fake" }
    var calls: [String] { lock.withLock { log } }
    func count(_ call: String) -> Int { calls.filter { $0 == call }.count }
    /// Calls that change something.
    var changes: [String] { calls.filter { !$0.hasPrefix("list ") && $0 != "home" } }
    func fail(list path: String, with error: RemoteFSError?) { lock.withLock { listFailures[path] = error } }
    /// "", "fail" or "hang".
    func setDownloads(_ mode: String) { lock.withLock { downloadMode = mode } }

    static func entry(_ name: String, folder: Bool = false, size: Int64 = 5, link: Bool = false) -> RemoteEntry {
        RemoteEntry(name: name, isDirectory: folder, isSymlink: link, size: size,
                    modified: Date(timeIntervalSinceNow: -3600), permissions: folder ? "drwxr-xr-x" : "-rw-r--r--")
    }

    init() {
        tree["/home/me"] = [Self.entry("zeta.bin", size: 9000), Self.entry("src", folder: true), Self.entry("notes.txt"),
                            Self.entry("a b's.txt", link: true), Self.entry("docs", folder: true)]
        tree["/home/me/docs"] = [Self.entry("readme.md")]
        tree["/home/me/src"] = []
    }

    func set(_ folder: String, _ entries: [RemoteEntry]) { lock.withLock { tree[folder] = entries } }

    func home() async throws -> String {
        lock.withLock { log.append("home") }
        return "/home/me"
    }
    func list(_ path: String) async throws -> [RemoteEntry] {
        try lock.withLock {
            log.append("list \(path)")
            if let e = listFailures[path] { throw e }
            return tree[path] ?? []
        }
    }
    func download(_ remotePath: String, to localURL: URL) async throws {
        let mode = lock.withLock { log.append("download \(remotePath)"); return downloadMode }
        try Data("bytes of \(remotePath)".utf8).write(to: localURL)
        if mode == "fail" { throw RemoteFSError.failed("Connection reset") }
        if mode == "hang" { try await Task.sleep(for: .seconds(30)) }
    }
    func put(_ localURL: URL, toPath path: String) async throws {
        let size = Int64((try? Data(contentsOf: localURL))?.count ?? -1)
        lock.withLock {
            let folder = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
            log.append("put \(path)")
            tree[folder, default: []].removeAll { $0.name == name }
            tree[folder, default: []].append(Self.entry(name, size: size))
        }
    }
    func setPermissions(_ permissions: String, of path: String) async throws {
        lock.withLock { log.append("chmod \(path)") }
    }
    /// Uploads that landed as `name`: the rename of their temp file into place.
    func uploads(_ name: String) -> Int {
        calls.filter { $0.hasPrefix("rename") && $0.contains(".bratty-upload-") && $0.hasSuffix(" -> /home/me/\(name)") }.count
    }
    /// Put an entry there, as if someone else had made it.
    func add(_ entry: RemoteEntry, to folder: String) { lock.withLock { tree[folder, default: []].append(entry) } }
    func makeDirectory(_ path: String) async throws {
        lock.withLock {
            log.append("mkdir \(path)")
            tree[(path as NSString).deletingLastPathComponent, default: []].append(Self.entry((path as NSString).lastPathComponent, folder: true))
            tree[path] = []
        }
    }
    func rename(_ path: String, to newPath: String) async throws { move("rename", path, newPath) }
    func renameNew(_ path: String, to newPath: String) async throws { move("renameNew", path, newPath) }
    private func move(_ verb: String, _ path: String, _ newPath: String) {
        lock.withLock {
            log.append("\(verb) \(path) -> \(newPath)")
            let folder = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
            let new = (newPath as NSString).lastPathComponent
            guard var entry = tree[folder]?.first(where: { $0.name == name }) else { return }
            entry.name = new
            tree[folder]!.removeAll { $0.name == name || $0.name == new }
            tree[folder]!.append(entry)
        }
    }
    func remove(_ entry: RemoteEntry, in directory: String) async throws {
        try lock.withLock {
            log.append("remove \(entry.name) in \(directory)")
            if entry.isDirectory, !(tree[RemoteFilesPanel.join(directory, entry.name)] ?? []).isEmpty {
                throw RemoteFSError.failed("Directory not empty")
            }
            tree[directory]?.removeAll { $0.name == entry.name }
        }
    }
}

@MainActor
private func key(_ c: BrattyController, _ code: UInt16, _ chars: String, _ mods: NSEvent.ModifierFlags = []) async {
    let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: c.window.windowNumber, context: nil, characters: chars,
                             charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    dispatchKey(e, window: c.window)
    await sleepMs(80)
}

@MainActor
func runSSHFilesUI() async -> Int32 {
    let r = Report()
    // Column widths a previous run left behind.
    func forgetColumns() {
        for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasSuffix(" remoteFiles") {
            UserDefaults.standard.removeObject(forKey: k)
        }
    }
    forgetColumns()
    let c = makeController()
    r.section = "ssh-files-ui"
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("bratty-ssh-ui-\(getpid())")
    let downloads = tmp.appendingPathComponent("Downloads"), local = tmp.appendingPathComponent("local")
    try? fm.createDirectory(at: downloads, withIntermediateDirectories: true)
    try? fm.createDirectory(at: local, withIntermediateDirectories: true)
    let suite = "io.github.w159.brattytest.ssh-ui.\(getpid())"
    c.defaults = UserDefaults(suiteName: suite)!
    defer {
        try? fm.removeItem(at: tmp)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
    let firstWorkspace = c.model.selected!
    let pane = firstWorkspace.focusedPane!
    _ = await sinks.waitReady(pane.id)

    // Menu and empty state.
    let item = NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" }?.items.first { $0.title == "Remote Files" }
    r.check("View > Remote Files is ⌥⌘F, unchecked", item?.keyEquivalent == "f"
            && item?.keyEquivalentModifierMask == [.command, .option] && item?.state == .off)
    let fullWidth = c.root.content.frame.width
    await cmd("f", option: true, window: c.window)
    guard let panel = c.remoteFilesPanel else { r.check("⌥⌘F shows the panel", false); return finish(r, c) }
    r.check("⌥⌘F shows the panel and checks the item", !panel.isHidden && item?.state == .on)
    r.check("…320pt on the trailing side, the terminal narrowed", panel.frame.width == 320
            && abs(panel.frame.maxX - c.root.bounds.width) < 0.5 && abs(c.root.content.frame.width - (fullWidth - 320)) < 0.5,
            "\(panel.frame) \(c.root.content.frame)")
    r.check("…the terminal keeps the keyboard", c.window.firstResponder === pane.surface)
    r.check("a pane without ssh shows the empty state", panel.messageLabel.stringValue == RemoteFilesPanel.noSessionText
            && !panel.messageLabel.isHidden && !panel.hintLabel.stringValue.isEmpty && panel.scroll.isHidden)

    // A session (the fake).
    let fake = FakeRemoteFS()
    c.remoteFilesProvider = { p in
        p === pane ? RemoteFilesTarget(key: AnyHashable("fake"), makeFileSystem: { fake }) : nil
    }
    panel.downloadsDirectory = downloads
    panel.transferLinger = .milliseconds(200)
    c.syncRemoteFiles()
    func names(_ nodes: [RemoteNode]) -> [String] { nodes.filter { $0.kind == .entry }.map(\.entry.name) }
    func node(_ name: String) -> RemoteNode? {
        var found: RemoteNode?
        panel.forEachNode { if $0.kind == .entry && $0.entry.name == name { found = $0 } }
        return found
    }
    func errors() -> [String] {
        var all: [String] = []
        panel.forEachNode { if case .error(let m) = $0.kind { all.append(m) } }
        return all
    }
    func titles() -> [String] { panel.pathControl.pathItems.map(\.title) }
    _ = await waitFor { names(panel.roots).count == 5 }
    r.check("the root is home, folders first, then by name",
            names(panel.roots) == ["docs", "src", "a b's.txt", "notes.txt", "zeta.bin"], "\(names(panel.roots))")
    r.check("…titled by the destination, path as components", panel.titleLabel.stringValue == "me@fake"
            && titles() == ["/", "home", "me"], "\(panel.titleLabel.stringValue) \(titles())")
    r.check("…the terminal still has the keyboard", c.window.firstResponder === pane.surface)

    // Expand.
    let docs = node("docs")!
    panel.outline.expandItem(docs)
    _ = await waitFor { names(docs.children ?? []) == ["readme.md"] }
    r.check("expanding a folder loads its children", names(docs.children ?? []) == ["readme.md"])
    panel.outline.collapseItem(docs)
    panel.outline.expandItem(docs)
    await sleepMs(100)
    r.check("…once", fake.count("list /home/me/docs") == 1, "\(fake.calls)")

    // Drop targets and drag out.
    r.check("a drop on a folder goes into it", panel.dropTarget(docs)?.folder == "/home/me/docs" && panel.dropTarget(docs)?.row === docs)
    r.check("…on a file in it, into that folder", panel.dropTarget(node("readme.md"))?.folder == "/home/me/docs")
    r.check("…elsewhere, into the current folder", panel.dropTarget(node("notes.txt"))?.folder == "/home/me"
            && panel.dropTarget(nil)?.folder == "/home/me")
    let writer = panel.outlineView(panel.outline, pasteboardWriterForItem: node("notes.txt")!) as? NSFilePromiseProvider
    r.check("dragging a file out promises it, a folder is refused", writer != nil
            && panel.outlineView(panel.outline, pasteboardWriterForItem: docs) == nil)
    if let writer, let promise = writer.userInfo as? RemotePromise {
        let url = tmp.appendingPathComponent("dragged.txt")
        var done = false, failure: Error?
        promise.filePromiseProvider(writer, writePromiseTo: url) { failure = $0; done = true }
        _ = await waitFor { done }
        r.check("…the drop downloads it there", done && failure == nil
                && (try? String(contentsOf: url, encoding: .utf8)) == "bytes of /home/me/notes.txt")
    }

    // Context menu.
    func row(_ name: String) -> Int { node(name).map { panel.outline.row(forItem: $0) } ?? -1 }
    let order = ["Download to Downloads", "Download To…", "Upload Files…", "New Folder", "Rename", "Delete",
                 "Copy Path", "Insert Path in Terminal", "Refresh"]
    let menu = NSMenu()
    menu.autoenablesItems = false
    func menuFor(_ clicked: Int, select: [String] = []) -> [NSMenuItem] {
        panel.outline.selectRowIndexes(IndexSet(select.map(row)), byExtendingSelection: false)
        panel.populate(menu, clickedRow: clicked)
        return menu.items.filter { !$0.isSeparatorItem }
    }
    func states(_ items: [NSMenuItem]) -> String { items.map { $0.isEnabled ? "1" : "0" }.joined() }
    var items = menuFor(row("notes.txt"))
    r.check("the context menu's items, in order", items.map(\.title) == ["Edit"] + order, "\(items.map(\.title))")
    r.check("…for a file: everything", states(items) == "1111111111", states(items))
    items = menuFor(row("docs"))
    r.check("…for a folder: no download", states(items) == "001111111", states(items))
    items = menuFor(row("notes.txt"), select: ["notes.txt", "zeta.bin"])
    r.check("…for two files: no upload, new folder or rename", states(items) == "110001111", states(items))
    items = menuFor(-1, select: ["notes.txt"])
    r.check("…on empty space: upload, new folder, refresh", states(items) == "001100001", states(items))
    func choose(_ title: String, on name: String?) {
        let items = menuFor(name.map(row) ?? -1)
        if let i = items.first(where: { $0.title == title }), let action = i.action { NSApp.sendAction(action, to: i.target, from: i) }
    }

    // New folder, rename, delete.
    func typeName(_ name: String, _ command: Selector = #selector(NSResponder.insertNewline(_:))) {
        guard let field = panel.editingField else { return }
        let editor = field.currentEditor() as? NSTextView ?? NSTextView()
        editor.string = name
        _ = panel.control(field, textView: editor, doCommandBy: command)
    }
    choose("New Folder", on: nil)
    r.check("New Folder names a new row in place", panel.editing?.kind == .draft && panel.editingField?.stringValue == "untitled folder")
    typeName("made")
    _ = await waitFor { node("made") != nil }
    r.check("…creates it and lists again", fake.changes.last == "mkdir /home/me/made" && node("made") != nil, "\(fake.changes)")
    r.check("…a refresh keeps the expanded folder", panel.outline.isItemExpanded(node("docs")))

    c.window.makeFirstResponder(panel.outline)
    panel.outline.selectRowIndexes([row("notes.txt")], byExtendingSelection: false)
    await key(c, 36, "\r")
    r.check("Return renames inline", panel.editing?.entry.name == "notes.txt")
    var changes = fake.changes.count
    typeName("other", #selector(NSResponder.cancelOperation(_:)))
    r.check("…Escape cancels", panel.editing == nil && fake.changes.count == changes)
    choose("Rename", on: "notes.txt")
    typeName("renamed.txt")
    _ = await waitFor { node("renamed.txt") != nil }
    r.check("…Return commits and lists again", fake.changes.last == "renameNew /home/me/notes.txt -> /home/me/renamed.txt"
            && node("renamed.txt") != nil && node("notes.txt") == nil, "\(fake.changes)")

    changes = fake.changes.count
    choose("Rename", on: "renamed.txt")
    typeName("ZETA.bin")
    _ = await waitFor { !errors().isEmpty || fake.changes.count > changes }
    await sleepMs(80)
    r.check("[ssh-files-ui] renaming onto an existing name says so and makes no rename call", fake.changes.count == changes
            && errors().contains { $0.contains("already exists") } && node("renamed.txt") != nil && node("zeta.bin") != nil,
            "\(fake.changes) \(errors())")

    changes = fake.changes.count
    choose("Rename", on: "renamed.txt")
    typeName("a/b")
    await sleepMs(80)
    r.check("an invalid name shows the error in place and makes no call", fake.changes.count == changes
            && errors().contains { $0.contains("a/b") }, "\(errors())")
    choose("New Folder", on: nil)
    typeName("..")
    await sleepMs(80)
    r.check("…also for a new folder", fake.changes.count == changes && errors().contains { $0.contains("..") }
            && panel.editing == nil)

    var asked: [String] = []
    panel.confirmDelete = { asked = $0; $1(false) }
    panel.outline.selectRowIndexes([row("renamed.txt")], byExtendingSelection: false)
    c.window.makeFirstResponder(panel.outline)
    await key(c, 51, "\u{7f}")
    r.check("the Delete key asks, naming the item; Cancel does nothing", asked == ["renamed.txt"] && fake.changes.count == changes)
    panel.confirmDelete = { asked = $0; $1(true) }
    choose("Delete", on: "renamed.txt")
    _ = await waitFor { node("renamed.txt") == nil }
    r.check("Delete removes and lists again", fake.changes.last == "remove renamed.txt in /home/me" && node("renamed.txt") == nil)
    choose("Delete", on: "docs")
    _ = await waitFor { !errors().isEmpty }
    r.check("a non-empty folder reports the error in place", errors().contains { $0.contains("Directory not empty") }
            && node("docs") != nil, "\(errors())")

    // Uploads and name clashes.
    func file(_ name: String, _ text: String) -> URL {
        let url = local.appendingPathComponent(name)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
    let one = file("one.txt", "1"), two = file("two.txt", "22")
    var clashes: [[String]] = []
    var choice = RemoteClashChoice.skip
    var reasons: [String?] = []
    panel.resolveClash = { clashes.append($0); reasons.append($1); $2(choice) }
    panel.upload([one, two], into: "/home/me")
    _ = await waitFor { node("one.txt") != nil && node("two.txt") != nil }
    r.check("uploading two files calls upload twice and they appear", fake.uploads("one.txt") == 1
            && fake.uploads("two.txt") == 1 && node("one.txt") != nil && node("two.txt") != nil
            && clashes.isEmpty, "\(fake.changes)")
    changes = fake.changes.count
    panel.upload([one, two], into: "/home/me")
    _ = await waitFor { clashes.count == 1 }
    await sleepMs(150)
    r.check("a name clash asks once per batch; Skip uploads nothing", clashes == [["one.txt", "two.txt"]]
            && fake.changes.count == changes, "\(clashes)")
    choice = .replace
    panel.upload([one], into: "/home/me")
    _ = await waitFor { fake.uploads("one.txt") == 2 }
    r.check("…Replace uploads over it", fake.uploads("one.txt") == 2 && reasons.last == .some(nil))
    choice = .keepBoth
    panel.upload([one], into: "/home/me")
    _ = await waitFor { node("one 2.txt") != nil }
    r.check("…Keep Both uploads under a new name", fake.uploads("one 2.txt") == 1
            && node("one 2.txt")?.entry.size == 1, "\(fake.changes)")

    _ = await waitFor { panel.transfers.isEmpty }
    clashes = []; choice = .skip; changes = fake.changes.count
    panel.upload([file("ZETA.bin", "z")], into: "/home/me")
    _ = await waitFor { !clashes.isEmpty || fake.changes.count > changes }
    await sleepMs(100)
    r.check("[ssh-files-ui] a name differing only in case asks, naming the existing file",
            clashes == [["zeta.bin"]] && fake.changes.count == changes, "\(clashes) \(fake.changes.suffix(2))")
    fake.add(FakeRemoteFS.entry("way", folder: false, link: true), to: "/home/me")
    for (name, what) in [("docs", "a folder"), ("way", "a symlink")] {
        _ = await waitFor { panel.transfers.isEmpty }
        clashes = []; reasons = []; choice = .replace; changes = fake.changes.count
        panel.upload([file(name, "x")], into: "/home/me")
        _ = await waitFor { !clashes.isEmpty }
        await sleepMs(150)
        r.check("[ssh-files-ui] Replace is not offered over \(what), and choosing it anyway does nothing",
                reasons.count == 1 && reasons[0] != nil && fake.changes.count == changes, "\(reasons) \(fake.changes.suffix(2))")
    }
    let many = (1...14).map { "file\($0)" }
    r.check("[ssh-files-ui] the delete sheet lists every name",
            (RemoteFilesPanel.nameList(many).documentView as? NSTextView)?.string == many.joined(separator: "\n"))
    r.check("[ssh-files-ui] a backslash is quoted the same for POSIX shells and fish",
            RemoteFilesPanel.shellQuoted(#"a\'b"#) == #"'a'\\''\''b'"#, RemoteFilesPanel.shellQuoted(#"a\'b"#))
    changes = fake.changes.count
    panel.upload([local], into: "/home/me")
    await sleepMs(100)
    r.check("a local folder is refused with a message", fake.changes.count == changes && errors().contains { $0.contains("folder") })

    // Downloads.
    _ = await waitFor { panel.transfers.isEmpty }
    r.check("finished transfers leave the list", panel.transfers.isEmpty && panel.footer.isHidden)
    var revealed: [URL] = []
    panel.reveal = { revealed.append($0) }
    // Opening a file is the editor's (`--ssh-editor`); this is the download that reveals.
    panel.download([node("zeta.bin")!], to: panel.downloadsDirectory, reveal: true)
    _ = await waitFor { revealed.count == 1 }
    choose("Download to Downloads", on: "zeta.bin")
    let second = downloads.appendingPathComponent("zeta 2.bin")
    _ = await waitFor { fm.fileExists(atPath: second.path) }
    let bytes = "bytes of /home/me/zeta.bin"
    r.check("a download can reveal the file", revealed.first?.lastPathComponent == "zeta.bin"
            && (try? String(contentsOf: downloads.appendingPathComponent("zeta.bin"), encoding: .utf8)) == bytes)
    r.check("…a taken name gets a unique one", (try? String(contentsOf: second, encoding: .utf8)) == bytes)
    fake.setDownloads("fail")
    choose("Download to Downloads", on: "zeta.bin")
    _ = await waitFor { panel.transfers.first?.failure != nil }
    await sleepMs(350)
    r.check("a failed transfer stays listed with its message", panel.transfers.first?.failure == "Connection reset" && !panel.footer.isHidden)
    if let t = panel.transfers.first { panel.cancel(t) }
    r.check("…until dismissed", panel.transfers.isEmpty)
    fake.setDownloads("hang")
    choose("Download to Downloads", on: "zeta.bin")
    _ = await waitFor { fake.count("download /home/me/zeta.bin") >= 4 }
    if let t = panel.transfers.first { panel.cancel(t) }
    await sleepMs(150)
    let left = (try? fm.contentsOfDirectory(atPath: downloads.path))?.sorted() ?? []
    r.check("cancelling leaves no partial file", panel.transfers.isEmpty && left == ["zeta 2.bin", "zeta.bin"], "\(left)")
    fake.setDownloads("")

    // Paths.
    choose("Copy Path", on: "a b's.txt")
    r.check("Copy Path", c.pasteboard.string(forType: .string) == "/home/me/a b's.txt")
    choose("Insert Path in Terminal", on: "a b's.txt")
    let quoted = "'/home/me/a b'\\''s.txt'"
    r.check("Insert Path types the quoted path, no Return", await sinks.wait(pane.id, contains: quoted)
            && !sinks.text(pane.id).contains(quoted + "\r") && !sinks.text(pane.id).contains(quoted + "\n"), sinks.text(pane.id))

    // Navigation and keys.
    panel.open(node("docs")!)
    _ = await waitFor { names(panel.roots) == ["readme.md"] }
    r.check("opening a folder makes it the root", panel.directory == "/home/me/docs" && titles() == ["/", "home", "me", "docs"],
            "\(titles())")
    c.window.makeFirstResponder(panel.outline)
    c.ensureFocus()
    r.check("a click into the list keeps the keyboard there", c.window.firstResponder === panel.outline)
    let before = fake.count("list /home/me/docs")
    await key(c, 15, "r", .command)
    r.check("⌘R refreshes while the panel has the keyboard", fake.count("list /home/me/docs") == before + 1)
    await key(c, 126, String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command, .function, .numericPad])
    _ = await waitFor { node("docs") != nil }
    r.check("⌘↑ goes up", panel.directory == "/home/me" && titles() == ["/", "home", "me"])
    panel.showPathComponent(1)
    r.check("a path component re-roots there", panel.directory == "/home", "\(panel.directory ?? "nil")")
    panel.show(directory: "/home/me")

    // Errors.
    fake.fail(list: "/home/me/src", with: .failed("Permission denied"))
    panel.show(directory: "/home/me/src")
    _ = await waitFor { errors() == ["Permission denied"] }
    r.check("a listing error shows the error row", errors() == ["Permission denied"] && !panel.scroll.isHidden, "\(errors())")
    let message = "Not connected. Log in with ssh in this pane first."
    fake.fail(list: "/home/me/src", with: .notConnected(message))
    panel.userRefresh()
    _ = await waitFor { !panel.messageLabel.isHidden }
    r.check("no shared connection shows its text", panel.messageLabel.stringValue == message && !panel.messageLabel.isHidden)
    fake.fail(list: "/home/me/src", with: nil)

    // Pane focus.
    let other = c.newWorkspace()
    _ = await waitFor { panel.messageLabel.stringValue == RemoteFilesPanel.noSessionText }
    r.check("focusing a pane without ssh empties the panel", panel.messageLabel.stringValue == RemoteFilesPanel.noSessionText
            && panel.roots.isEmpty)
    var lists = fake.count("list /home/me/src")
    c.select(firstWorkspace)
    _ = await waitFor { fake.count("list /home/me/src") > lists }
    r.check("…focusing it again lists the same folder", panel.directory == "/home/me/src" && fake.count("list /home/me/src") > lists)

    // Width.
    panel.width = 450
    c.root.layoutSubtreeIfNeeded()
    r.check("the width is remembered", panel.frame.width == 450 && c.defaults.double(forKey: RemoteFilesPanel.widthKey) == 450
            && RemoteFilesPanel(controller: c).width == 450, "\(panel.frame)")
    panel.width = 50
    let narrow = panel.width
    panel.width = 900
    r.check("…between 200 and 600", narrow == 200 && panel.width == 600)

    // Hidden.
    await cmd("f", option: true, window: c.window)
    r.check("⌥⌘F hides the panel and unchecks the item", panel.isHidden && item?.state == .off
            && abs(c.root.content.frame.width - fullWidth) < 0.5)
    lists = fake.calls.count
    c.select(other)
    c.select(firstWorkspace)
    c.syncRemoteFiles()
    panel.reload()
    await sleepMs(700)
    r.check("a hidden panel reads nothing", fake.calls.count == lists, "\(fake.calls.suffix(3))")

    // Auto-open: follows the pane's foreground ssh, from the once-a-second tick.
    let provider = c.remoteFilesProvider
    func tick() { c.refreshRows(); c.root.layoutSubtreeIfNeeded() }
    tick()
    r.check("[ssh-files-ui] a manual hide is respected while the session lasts", panel.isHidden)
    c.remoteFilesProvider = { _ in nil }
    tick()
    c.remoteFilesProvider = provider
    tick()
    r.check("[ssh-files-ui] the panel opens by itself for an ssh pane, the terminal keeps the keyboard",
            !panel.isHidden && item?.state == .on && c.window.firstResponder === pane.surface)
    c.select(other)
    r.check("[ssh-files-ui] …and hides on a pane without ssh", panel.isHidden && item?.state == .off)
    c.select(firstWorkspace)
    r.check("[ssh-files-ui] …and is back with the ssh pane", !panel.isHidden)
    c.settings.remoteFilesAutoOpen = false
    tick()
    let offHidden = panel.isHidden
    c.select(other)
    c.select(firstWorkspace)
    r.check("[ssh-files-ui] with the setting off nothing opens by itself", offHidden && panel.isHidden)
    c.settings.remoteFilesAutoOpen = true
    tick()

    // Collapse.
    panel.width = 420
    c.toggleRemoteFiles(fromKeyboard: true)
    c.root.layoutSubtreeIfNeeded()
    r.check("[ssh-files-ui] ⌥⌘F collapses an auto-shown panel to a 28pt rail", panel.isCollapsed && !panel.isHidden
            && panel.frame.width == 28 && abs(c.root.content.frame.width - (fullWidth - 28)) < 0.5, "\(panel.frame)")
    lists = fake.calls.count
    c.select(other)
    c.select(firstWorkspace)
    tick()
    panel.reload()
    await sleepMs(700)
    r.check("[ssh-files-ui] collapsed, the panel makes no remote calls", panel.isCollapsed && fake.calls.count == lists,
            "\(fake.calls.suffix(3))")
    r.check("[ssh-files-ui] collapsed survives pane switches and a new panel", panel.isCollapsed
            && RemoteFilesPanel(controller: c).isCollapsed)
    panel.railButton.performClick(nil)
    c.root.layoutSubtreeIfNeeded()
    _ = await waitFor { fake.calls.count > lists }
    r.check("[ssh-files-ui] the rail expands to the remembered width and lists again", !panel.isCollapsed
            && panel.frame.width == 420 && fake.calls.count > lists && panel.railButton.toolTip == "Show Remote Files",
            "\(panel.frame)")
    panel.collapseButton.performClick(nil)
    let byChevron = panel.isCollapsed
    c.toggleRemoteFiles()
    r.check("[ssh-files-ui] the chevron collapses, the menu item expands", byChevron && !panel.isCollapsed && !panel.isHidden)

    // Columns.
    panel.show(directory: "/home/me")
    _ = await waitFor { !names(panel.roots).isEmpty }
    let columns = panel.outline.tableColumns
    func resize(_ w: CGFloat) {
        panel.width = w
        c.root.layoutSubtreeIfNeeded()
        panel.layoutSubtreeIfNeeded()
    }
    for w: CGFloat in [240, 320, 520] {
        resize(w)
        let visible = columns.filter { !$0.isHidden }
        let total = visible.reduce(0) { $0 + $1.width + panel.outline.intercellSpacing.width }
        let clip = panel.scroll.contentView.bounds.width
        let body = NSRect(x: 1, y: 58, width: w - 1, height: panel.bounds.height - 58 - panel.footer.frame.height)
        r.check("[ssh-files-ui] at \(Int(w)) the list fills the body and nothing overflows", panel.scroll.frame == body
                && total <= clip + 0.5 && panel.outline.frame.width <= clip + 0.5 && columns[0].width >= 120
                && columns[2].isHidden == (w < 280),
                "\(panel.scroll.frame) total \(total) clip \(clip) outline \(panel.outline.frame.width) \(columns.map(\.width))")
        let cells = columns.indices.filter { !columns[$0].isHidden }.map { i -> Bool in
            guard let cell = panel.outline.view(atColumn: i, row: 0, makeIfNecessary: true) as? NSTableCellView,
                  let field = cell.textField else { return false }
            cell.layoutSubtreeIfNeeded()
            return field.alignment == columns[i].headerCell.alignment && field.frame.minX >= 0
                && field.frame.maxX <= cell.bounds.width + 0.5
        }
        r.check("[ssh-files-ui] at \(Int(w)) cells align with their headers and stay inside", cells.allSatisfy { $0 }, "\(cells)")
    }
    resize(320)
    let at320 = columns.map(\.width)
    resize(520)
    r.check("[ssh-files-ui] widening the panel grows Name only", abs(columns[0].width - at320[0] - 200) < 1
            && columns[1].width == at320[1] && columns[2].width == at320[2], "\(at320) \(columns.map(\.width))")
    columns[1].width = 90
    c.root.layoutSubtreeIfNeeded()
    let again = RemoteFilesPanel(controller: c)
    r.check("[ssh-files-ui] a column width persists", again.outline.tableColumns[1].width == 90,
            "\(again.outline.tableColumns.map(\.width))")
    forgetColumns()

    return finish(r, c)
}
