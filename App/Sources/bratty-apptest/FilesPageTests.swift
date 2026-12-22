import AppKit
import BrattyTerminal
@testable import BrattyUI

// `bratty-apptest --files-page`: the Files page over a temp folder on this Mac and over the fake
// sftp tool. `--files-page-shots D`: its pictures. Nothing outside the temp folders is touched.

@MainActor
private final class FilesFixture {
    let c = makeController()
    let fm = FileManager.default
    let dir: URL, project: URL, outside: URL, trash: URL, downloads: URL
    let suite = "io.github.w159.brattytest.files.\(getpid())"
    let pane: Pane
    var page: FilesPage!

    init(_ name: String) {
        dir = URL(fileURLWithPath: "/tmp/bratty-files-\(name)-\(getpid())", isDirectory: true)
        project = dir.appendingPathComponent("project")
        outside = dir.appendingPathComponent("outside")
        trash = dir.appendingPathComponent("trash")
        downloads = dir.appendingPathComponent("downloads")
        try? fm.removeItem(at: dir)
        for d in [project, outside, trash, downloads] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
        c.defaults = UserDefaults(suiteName: suite)!
        pane = c.model.selected!.focusedPane!
    }
    func cleanUp() {
        try? fm.removeItem(at: dir)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
    func write(_ path: String, _ text: String) {
        let url = project.appendingPathComponent(path)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
    func exists(_ url: URL) -> Bool { (try? fm.attributesOfItem(atPath: url.path)) != nil }

    /// Opens the sidebar on Files, on `project`.
    func open(width: Double) -> Bool {
        pane.cwd = project.path
        c.settings.remoteFilesAutoOpen = false
        c.remoteFilesProvider = { _ in nil }
        c.toggleFiles()
        page = c.filesPage
        guard page != nil else { return false }
        page.downloadsDirectory = downloads
        page.transferLinger = .seconds(60)
        let trash = trash
        page.makeLocal = { root in
            LocalFS(root: root, trash: { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent($0.lastPathComponent)) })
        }
        c.sidePanel?.setWidth(width)
        c.root.layoutSubtreeIfNeeded()
        page.userRefresh()
        page.show(directory: project.path)
        return true
    }

    func node(_ name: String) -> FileNode? {
        var found: FileNode?
        page.forEachNode { if $0.kind == .entry && $0.entry.name == name { found = $0 } }
        return found
    }
    func rows() -> [String] {
        (0..<page.outline.numberOfRows).compactMap { (page.outline.item(atRow: $0) as? FileNode)?.entry.name }
    }
    func select(_ names: [String]) {
        page.outline.selectRowIndexes(IndexSet(names.compactMap { node($0).map { page.outline.row(forItem: $0) } }),
                                      byExtendingSelection: false)
    }
    func expand(_ name: String) async {
        if let n = node(name) { await page.expandAndLoad(n) }
        await sleepMs(60)
    }
    func press(_ code: UInt16, _ chars: String, _ mods: NSEvent.ModifierFlags = []) async {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                 windowNumber: c.window.windowNumber, context: nil, characters: chars,
                                 charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
        dispatchKey(e, window: c.window)
        await sleepMs(60)
    }
    /// The context menu of `name` (nil: empty space).
    func choose(_ title: String, on name: String?) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let name { select([name]) } else { page.outline.deselectAll(nil) }
        page.populate(menu, clickedRow: name.flatMap(node).map { page.outline.row(forItem: $0) } ?? -1)
        if let i = menu.items.first(where: { $0.title == title }), i.isEnabled, let action = i.action {
            NSApp.sendAction(action, to: i.target, from: i)
        }
    }
    func more(_ title: String) {
        let items = page.moreMenu().items.flatMap { [$0] + ($0.submenu?.items ?? []) }
        if let i = items.first(where: { $0.title == title }), let action = i.action { NSApp.sendAction(action, to: i.target, from: i) }
    }
    func typeName(_ name: String) {
        guard let field = page.editingField else { return }
        let editor = field.currentEditor() as? NSTextView ?? NSTextView()
        editor.string = name
        _ = page.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
    }
}

@MainActor
func runFilesPage() async -> Int32 {
    let r = Report()
    r.section = "files-page"
    let f = FilesFixture("page")
    defer { f.cleanUp() }
    let c = f.c, fm = f.fm
    f.write("src/main.swift", "print(1)\n")
    f.write("src/deep/inner.txt", "inner")
    f.write("docs/guide.md", "# Guide\n")
    f.write("README.md", "# Read me\n")
    f.write("notes.txt", "notes")
    f.write(".env", "A=1")
    try? "precious".write(to: f.outside.appendingPathComponent("precious.txt"), atomically: true, encoding: .utf8)
    try? fm.createSymbolicLink(at: f.project.appendingPathComponent("way-out"), withDestinationURL: f.outside)
    try? fm.createSymbolicLink(at: f.project.appendingPathComponent("docs/leak"), withDestinationURL: f.outside)
    _ = await sinks.waitReady(f.pane.id)
    guard f.open(width: 420), let page = f.page else { r.check("the sidebar opens on Files", false); return finish(r, c) }

    // Listing, order, menu.
    _ = await waitFor { f.node("notes.txt") != nil }
    r.check("the tree shows the pane's folder, folders first", f.rows() == ["docs", "src", ".env", "notes.txt", "README.md", "way-out"],
            "\(f.rows())")
    r.check("the crumbs end at the folder", page.crumbs.last?.path == f.project.path, "\(page.crumbs)")
    r.check("the ... menu has the reference's items", ["Upload here...", "Working folder", "Hide hidden files", "New file",
            "New folder", "Refresh", "Sort by"].allSatisfy { title in page.moreMenu().items.contains { $0.title == title } })
    r.check("the rows are 28pt", page.outline.rowHeight == 28)
    f.more("Hide hidden files")
    r.check("Hide hidden files", !f.rows().contains(".env"), "\(f.rows())")
    f.more("Show hidden files")
    r.check("...and show them again", f.rows().contains(".env"))
    await f.expand("src")
    r.check("a folder expands in place, indented", f.rows().contains("main.swift")
            && page.outline.level(forItem: f.node("main.swift")) == 1, "\(f.rows())")
    f.more("Name")
    let reversed = f.rows()
    f.more("Name")
    r.check("Sort by turns around when chosen again", reversed.first == "src" && f.rows().first == "docs", "\(reversed)")

    f.select(["main.swift"])
    page.userRefresh()
    await sleepMs(300)
    r.check("a refresh keeps the selection inside folders", page.selectedNodes.map(\.entry.name) == ["main.swift"],
            "\(page.selectedNodes.map(\.entry.name))")

    // Filter as you type.
    c.window.makeFirstResponder(page.outline)
    for ch in "main" { await f.press(0, String(ch)) }
    r.check("typing filters, keeping the folder above the match", page.filter == "main" && f.rows() == ["src", "main.swift"],
            "\(page.filter) \(f.rows())")
    await f.press(51, "\u{7f}")
    r.check("Delete edits the filter", page.filter == "mai" && f.node("main.swift") != nil)
    await f.press(53, "\u{1b}")
    r.check("Escape clears it", page.filter.isEmpty && f.rows().contains("notes.txt"))

    // Follow and pin.
    f.pane.cwd = f.project.appendingPathComponent("docs").path
    c.syncRemoteFiles()
    _ = await waitFor { f.node("guide.md") != nil }
    r.check("it follows the pane's folder", page.directory == f.pane.cwd && f.node("guide.md") != nil, "\(page.directory ?? "")")
    f.more("Pin folder")
    f.pane.cwd = f.project.path
    c.syncRemoteFiles()
    await sleepMs(80)
    r.check("pinned, it stays", page.pinned && page.directory == f.project.appendingPathComponent("docs").path && !page.pinButton.isHidden)
    page.pinButton.performClick(nil)
    _ = await waitFor { f.node("notes.txt") != nil }
    r.check("unpinned, it follows again", !page.pinned && page.directory == f.project.path, "\(page.directory ?? "")")
    page.show(directory: f.outside.path)
    f.more("Working folder")
    _ = await waitFor { f.node("notes.txt") != nil }
    r.check("Working folder goes back", page.directory == f.project.path)

    // Preview and keep.
    func editors() -> [RemoteEditor] { c.contentPanes.compactMap { $0.content as? RemoteEditor } }
    c.window.makeFirstResponder(page.outline)
    page.activate(f.node("notes.txt")!)
    let loaded = await waitFor { editors().first?.state == .loaded }
    r.check("a local file opens in the editor", loaded, "\(String(describing: editors().first?.state))")
    r.check("a single click previews in a slanted-title tab", editors().count == 1 && editors().first?.isPreview == true)
    r.check("...and the tree keeps the keyboard", c.window.firstResponder === page.outline)
    page.activate(f.node("README.md")!)
    _ = await waitFor { editors().count == 1 && editors().first?.path.hasSuffix("README.md") == true }
    r.check("the next preview replaces it", editors().count == 1 && editors().first?.path.hasSuffix("README.md") == true,
            "\(editors().map(\.path))")
    page.open(f.node("README.md")!)
    r.check("a double click keeps it", editors().first?.isPreview == false)
    page.activate(f.node("notes.txt")!)
    await sleepMs(150)
    r.check("...so the next preview opens beside it", editors().count == 2)
    c.selectTab(f.pane)

    // Paths, drag.
    f.choose("Copy Path", on: "notes.txt")
    r.check("Copy Path", c.pasteboard.string(forType: .string) == f.project.appendingPathComponent("notes.txt").path)
    f.choose("Insert Path in Terminal", on: "notes.txt")
    r.check("Insert Path types the quoted path", await sinks.wait(f.pane.id, contains: "'\(f.project.path)/notes.txt'"))
    let drag = page.outlineView(page.outline, pasteboardWriterForItem: f.node("notes.txt")!) as? NSURL
    r.check("a local row drags as its file, so the terminal types its path", drag?.path == f.project.path + "/notes.txt")
    var revealed: [URL] = []
    page.reveal = { revealed.append($0) }
    f.choose("Reveal in Finder", on: "notes.txt")
    r.check("Reveal in Finder", revealed.first?.lastPathComponent == "notes.txt")

    // New, rename.
    f.more("New file")
    f.typeName("new.txt")
    _ = await waitFor { f.node("new.txt") != nil }
    r.check("New file creates an empty file", fm.contents(atPath: f.project.path + "/new.txt") == Data())
    f.more("New folder")
    f.typeName("made")
    _ = await waitFor { f.node("made") != nil }
    r.check("New folder creates it", f.node("made")?.entry.isDirectory == true)
    f.choose("New File", on: "made")
    _ = await waitFor { page.editing != nil }
    f.typeName("in-made.txt")
    _ = await waitFor { f.node("in-made.txt") != nil }
    r.check("...and a new file goes into the clicked folder", f.exists(f.project.appendingPathComponent("made/in-made.txt")))
    f.select(["new.txt"])
    c.window.makeFirstResponder(page.outline)
    await f.press(36, "\r")
    f.typeName("renamed.txt")
    _ = await waitFor { f.node("renamed.txt") != nil }
    r.check("Return renames", f.exists(f.project.appendingPathComponent("renamed.txt")) && !f.exists(f.project.appendingPathComponent("new.txt")))
    f.choose("Rename", on: "renamed.txt")
    f.typeName("NOTES.txt")
    await sleepMs(150)
    r.check("a rename never lands on another file", f.exists(f.project.appendingPathComponent("renamed.txt"))
            && (try? String(contentsOf: f.project.appendingPathComponent("notes.txt"), encoding: .utf8)) == "notes")

    // Delete: to the Trash, never through a link.
    var asked: [String] = []
    page.confirmDelete = { asked = $0; $1(false) }
    f.select(["renamed.txt"])
    await f.press(51, "\u{7f}")
    r.check("Delete asks first", asked == ["renamed.txt"] && f.exists(f.project.appendingPathComponent("renamed.txt")))
    page.confirmDelete = { asked = $0; $1(true) }
    f.choose("Move to Trash", on: "renamed.txt")
    _ = await waitFor { f.node("renamed.txt") == nil }
    r.check("...then moves to the Trash", f.exists(f.trash.appendingPathComponent("renamed.txt")))
    f.select(["notes.txt", ".env"])
    await f.press(51, "\u{8}", .command)
    _ = await waitFor { f.node(".env") == nil && f.node("notes.txt") == nil }
    r.check("Cmd-Delete removes a multi-selection", f.exists(f.trash.appendingPathComponent(".env"))
            && f.exists(f.trash.appendingPathComponent("notes.txt")))
    f.choose("Move to Trash", on: "way-out")
    _ = await waitFor { f.node("way-out") == nil }
    r.check("deleting a link removes the link only", f.exists(f.outside.appendingPathComponent("precious.txt"))
            && !f.exists(f.project.appendingPathComponent("way-out")))
    await f.expand("docs")
    let leak = f.node("leak")
    r.check("a link to a folder is never opened in place, so nothing behind it can be picked for delete",
            leak != nil && !page.outline.isExpandable(leak) && f.node("precious.txt") == nil, "\(f.rows())")
    f.choose("Move to Trash", on: "leak")
    _ = await waitFor { f.node("leak") == nil }
    r.check("...deleting it leaves what it points at", !f.exists(f.project.appendingPathComponent("docs/leak"))
            && f.exists(f.outside.appendingPathComponent("precious.txt")))
    try? fm.createSymbolicLink(at: f.project.appendingPathComponent("jump"), withDestinationURL: f.outside)
    page.userRefresh()
    _ = await waitFor { f.node("jump") != nil }
    page.open(f.node("jump")!)
    r.check("a double click on a folder link goes to the real folder", page.directory == f.outside.resolvingSymlinksInPath().path,
            "\(page.directory ?? "")")
    page.show(directory: f.project.path)
    _ = await waitFor { f.node("src") != nil }

    // Upload and copy.
    let source = f.dir.appendingPathComponent("source")
    try? fm.createDirectory(at: source.appendingPathComponent("folder"), withIntermediateDirectories: true)
    try? "up".write(to: source.appendingPathComponent("up.txt"), atomically: true, encoding: .utf8)
    try? "nested".write(to: source.appendingPathComponent("folder/n.txt"), atomically: true, encoding: .utf8)
    page.chooseFiles = { $0([source.appendingPathComponent("up.txt"), source.appendingPathComponent("folder")]) }
    page.userRefresh()
    f.more("Upload here...")
    _ = await waitFor { f.node("up.txt") != nil && f.node("folder") != nil }
    r.check("Upload here copies files and folders in", f.exists(f.project.appendingPathComponent("folder/n.txt"))
            && f.exists(f.project.appendingPathComponent("up.txt")))
    r.check("a drop on a folder goes into it", page.dropTarget(f.node("src"))?.folder == f.project.path + "/src")
    f.choose("Copy to Downloads", on: "up.txt")
    _ = await waitFor { f.exists(f.downloads.appendingPathComponent("up.txt")) }
    r.check("Copy to Downloads", f.exists(f.downloads.appendingPathComponent("up.txt")))

    // Git marks.
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.arguments = ["-C", f.project.path, "init", "-q"]
    git.environment = ["HOME": f.dir.path, "GIT_CONFIG_NOSYSTEM": "1"]
    try? git.run()
    git.waitUntilExit()
    page.userRefresh()
    _ = await waitFor(5) { !page.gitMarks.isEmpty }
    r.check("git marks", page.gitMarks[f.project.path + "/README.md"] == .untracked, "\(page.gitMarks)")

    // Empty, error, theme.
    page.show(directory: f.outside.path)
    try? fm.removeItem(at: f.outside.appendingPathComponent("precious.txt"))
    page.userRefresh()
    _ = await waitFor { page.messageLabel.stringValue == "This folder is empty" }
    r.check("empty state", page.messageLabel.stringValue == "This folder is empty")
    page.show(directory: f.dir.appendingPathComponent("gone").path)
    _ = await waitFor {
        var failed = false
        page.forEachNode { if case .error = $0.kind { failed = true } }
        return failed
    }
    r.check("error state", f.rows().count == 1)

    // The ssh side: the fake sftp tool.
    let remote = f.dir.appendingPathComponent("remote")
    let home = remote.appendingPathComponent("root/home/me")
    try? fm.createDirectory(at: home.appendingPathComponent("logs"), withIntermediateDirectories: true)
    try? "hello".write(to: home.appendingPathComponent("hello.txt"), atomically: true, encoding: .utf8)
    let tool = remote.appendingPathComponent("sftp")
    try? fakeSFTP.write(to: tool, atomically: true, encoding: .utf8)
    chmod(tool.path, 0o755)
    let fs = SFTPFileSystem(destination: SSHDestination(destination: "me@host"), controlDirectory: c.paths.sshControlDirectory() ?? "",
                            environment: ["BRATTY_SFTP_BIN": tool.path])
    page.togglePin(nil)
    page.togglePin(nil)
    c.remoteFilesProvider = { _ in RemoteFilesTarget(key: AnyHashable("sftp"), makeFileSystem: { fs }) }
    c.syncRemoteFiles()
    _ = await waitFor(8) { f.node("hello.txt") != nil }
    r.check("over ssh: the login folder, crumbs from the host", f.rows() == ["logs", "hello.txt"]
            && page.crumbs.map(\.title) == [fs.displayName, "~"], "\(f.rows()) \(page.crumbs)")
    f.more("New file")
    f.typeName("made.txt")
    _ = await waitFor(8) { f.node("made.txt") != nil }
    r.check("over ssh: New file", f.exists(home.appendingPathComponent("made.txt")))
    f.more("New folder")
    f.typeName("dir")
    _ = await waitFor(8) { f.node("dir") != nil }
    r.check("over ssh: New folder", f.exists(home.appendingPathComponent("dir")))
    f.choose("Rename", on: "made.txt")
    f.typeName("moved.txt")
    _ = await waitFor(8) { f.node("moved.txt") != nil }
    r.check("over ssh: Rename", f.exists(home.appendingPathComponent("moved.txt")))
    f.choose("Delete", on: "moved.txt")
    _ = await waitFor(8) { f.node("moved.txt") == nil }
    r.check("over ssh: Delete", !f.exists(home.appendingPathComponent("moved.txt")))
    page.upload([source.appendingPathComponent("up.txt")], into: "/home/me")
    _ = await waitFor(8) { f.node("up.txt") != nil }
    r.check("over ssh: upload", f.exists(home.appendingPathComponent("up.txt")))
    f.choose("Download to Downloads", on: "hello.txt")
    _ = await waitFor(8) { f.exists(f.downloads.appendingPathComponent("hello.txt")) }
    r.check("over ssh: download", f.exists(f.downloads.appendingPathComponent("hello.txt")))
    try? "auth".write(to: remote.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
    page.userRefresh()
    _ = await waitFor(8) { !page.retryButton.isHidden }
    r.check("over ssh: a lost connection says so and offers Try Again", !page.retryButton.isHidden
            && !page.messageLabel.stringValue.isEmpty)
    try? fm.removeItem(at: remote.appendingPathComponent("mode"))
    page.retryButton.performClick(nil)
    _ = await waitFor(8) { f.node("hello.txt") != nil }
    r.check("...and Try Again lists", f.node("hello.txt") != nil && page.retryButton.isHidden)

    return finish(r, c)
}

@MainActor
func runFilesPageShots(_ out: URL) async -> Int32 {
    let f = FilesFixture("shots")
    defer {
        f.cleanUp()
        f.c.shutdown()
    }
    try? f.fm.createDirectory(at: out, withIntermediateDirectories: true)
    for name in [".agents", ".claude", ".config", "assets", "docs", "scripts"] {
        try? f.fm.createDirectory(at: f.project.appendingPathComponent(name), withIntermediateDirectories: true)
    }
    f.write(".context-mode/reports/doctor-2026-12-21T23-07-33-640Z.md", "# Summary\n")
    f.write(".context-mode/hook-errors.log", "")
    f.write("README.md", "# Read me\n")
    f.write("Package.swift", "// swift\n")
    f.write("quarterly-infrastructure-review-notes-and-action-items.txt", "x")
    // A repo with one edited, one new file: the quiet git marks.
    func git(_ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", f.project.path, "-c", "user.name=t", "-c", "user.email=t@example.invalid"] + args
        p.environment = ["HOME": f.dir.path, "GIT_CONFIG_NOSYSTEM": "1"]
        try? p.run()
        p.waitUntilExit()
    }
    git(["init", "-q"])
    git(["add", "-A"])
    git(["commit", "-qm", "seed"])
    f.write("README.md", "# Read me\nedited\n")
    f.write("docs/new.md", "new")
    var ok = true
    func shoot(_ name: String) {
        guard let panel = f.c.sidePanel else { return }
        f.c.root.layoutSubtreeIfNeeded()
        panel.layoutSubtreeIfNeeded()
        let size = panel.bounds.size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        panel.effectiveAppearance.performAsCurrentDrawingAppearance { panel.cacheDisplay(in: panel.bounds, to: rep) }
        let url = out.appendingPathComponent(name)
        do { try rep.representation(using: .png, properties: [:])!.write(to: url); print("wrote \(url.path)") }
        catch { print("FAIL  [files-page-shots] \(error)"); ok = false }
    }
    f.c.window.setContentSize(NSSize(width: 1400, height: 720))
    guard f.open(width: 420), let page = f.page else { print("FAIL  [files-page-shots] no page"); return 1 }
    _ = await waitFor { f.node("README.md") != nil }
    await f.expand(".context-mode")
    await f.expand("reports")
    f.select(["doctor-2026-12-21T23-07-33-640Z.md"])
    for (dark, mode) in [(true, "dark"), (false, "light")] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        f.c.window.appearance = NSApp.appearance
        f.c.window.makeFirstResponder(page.outline)
        for width in [300, 420, 640] {
            f.c.sidePanel?.setWidth(Double(width))
            f.c.root.layoutSubtreeIfNeeded()
            page.userRefresh()
            await sleepMs(200)
            shoot("files-\(mode)-\(width).png")
        }
    }
    NSApp.appearance = NSAppearance(named: .darkAqua)
    f.c.window.appearance = NSApp.appearance
    f.c.sidePanel?.setWidth(420)
    page.setFilter("read")
    await sleepMs(100)
    shoot("files-dark-filter.png")
    page.setFilter("")
    // A new folder being named.
    page.insertDraft(in: nil, folder: true)
    await sleepMs(100)
    shoot("files-dark-naming.png")
    page.cancelEdit()
    // Transfers in the footer: one running, one failed.
    let slow = FakeRemoteFS()
    f.c.remoteFilesProvider = { _ in RemoteFilesTarget(key: AnyHashable("slow"), makeFileSystem: { slow }) }
    f.c.syncRemoteFiles()
    _ = await waitFor { f.node("zeta.bin") != nil }
    for (name, how) in [("notes.txt", "fail"), ("zeta.bin", "hang")] {
        slow.setDownloads(how)
        if let node = f.node(name) { page.download([node], to: f.downloads, reveal: false) }
        _ = await waitFor { slow.calls.contains("download /home/me/\(name)") }
        await sleepMs(100)
    }
    shoot("files-dark-transfers.png")
    page.transfers.forEach { page.cancel($0) }
    f.c.remoteFilesProvider = { _ in nil }
    f.c.syncRemoteFiles()
    try? f.fm.createDirectory(at: f.project.appendingPathComponent("empty"), withIntermediateDirectories: true)
    page.show(directory: f.project.appendingPathComponent("empty").path)
    await sleepMs(200)
    shoot("files-dark-empty.png")
    f.c.remoteFilesProvider = { _ in
        RemoteFilesTarget(key: AnyHashable("lost")) {
            let fake = FakeRemoteFS()
            fake.fail(list: "/home/me", with: .notConnected("Not connected. Log in with ssh in this pane first."))
            return fake
        }
    }
    f.c.syncRemoteFiles()
    await sleepMs(200)
    shoot("files-dark-lost.png")
    return ok ? 0 : 1
}
