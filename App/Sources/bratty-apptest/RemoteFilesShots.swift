import AppKit
@testable import BrattyUI

// `bratty-apptest --remote-files-shots <dir>`: PNGs (2x) of the remote file panel over an in-memory
// file system. The window is never ordered front.

@MainActor
func runRemoteFilesShots(_ dir: URL) async -> Int32 {
    for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasSuffix(" remoteFiles") {
        UserDefaults.standard.removeObject(forKey: k)
    }
    let c = makeController()
    let suite = "io.github.w159.brattytest.shots.\(getpid())"
    c.defaults = UserDefaults(suiteName: suite)!
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-shots-\(getpid())")
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: tmp)
        UserDefaults.standard.removePersistentDomain(forName: suite)
        c.shutdown()
    }
    func entry(_ name: String, folder: Bool = false, size: Int64 = 0, days: Double, link: Bool = false) -> RemoteEntry {
        RemoteEntry(name: name, isDirectory: folder, isSymlink: link, size: size,
                    modified: Date(timeIntervalSinceNow: -days * 86400 - 60), permissions: folder ? "drwxr-xr-x" : "-rw-r--r--")
    }
    let fake = FakeRemoteFS()
    fake.set("/home/me", [
        entry("Documents", folder: true, days: 0), entry("logs", folder: true, days: 3), entry("projects", folder: true, days: 40),
        entry("backups", folder: true, days: 400),
        entry("README.md", size: 312, days: 0), entry("deploy.sh", size: 4_812, days: 1), entry("photo.png", size: 1_830_000, days: 12),
        entry("report-final.pdf", size: 24_500_000, days: 75), entry("database.sql.gz", size: 2_400_000_000, days: 200),
        entry("quarterly-infrastructure-review-notes-and-action-items-v2.txt", size: 88_000, days: 1095),
        entry("current", size: 24, days: 30, link: true), entry("notes.json", size: 950, days: 700),
    ])
    fake.set("/home/me/Documents", [entry("contracts", folder: true, days: 9), entry("budget.xlsx", size: 56_000, days: 2),
                                     entry("minutes.docx", size: 132_000, days: 20)])

    var ok = true
    func panel(width: CGFloat, dark: Bool, session: Bool) async -> (RemoteFilesPanel, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: width, height: 520),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let p = RemoteFilesPanel(controller: c)
        p.frame = NSRect(x: 0, y: 0, width: width, height: 520)
        window.contentView = p
        p.downloadsDirectory = tmp
        p.transferLinger = .seconds(60)
        if session {
            p.follow(RemoteFilesTarget(key: AnyHashable("fake"), makeFileSystem: { fake }), paneID: "shot")
            _ = await waitFor { p.roots.contains { $0.entry.name == "Documents" } }
            var folder: RemoteNode?
            p.forEachNode { if $0.entry.name == "Documents" { folder = $0 } }
            if let folder { await p.expandAndLoad(folder) }
            for (name, mode) in [("photo.png", "fail"), ("database.sql.gz", "hang")] {
                fake.setDownloads(mode)
                var node: RemoteNode?
                p.forEachNode { if $0.entry.name == name { node = $0 } }
                if let node { p.download([node], to: tmp, reveal: false) }
                _ = await waitFor { mode == "fail" ? p.transfers.contains { $0.failure != nil } : fake.calls.last?.hasPrefix("download") == true }
            }
            await sleepMs(100)
        }
        return (p, window)
    }
    func shoot(_ p: RemoteFilesPanel, _ name: String) {
        p.needsLayout = true
        p.layoutSubtreeIfNeeded()
        p.display()
        let size = p.bounds.size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        p.effectiveAppearance.performAsCurrentDrawingAppearance { p.cacheDisplay(in: p.bounds, to: rep) }
        let out = dir.appendingPathComponent(name)
        do { try rep.representation(using: .png, properties: [:])!.write(to: out); print("wrote \(out.path)") }
        catch { print("FAIL  [files-shots] \(error)"); ok = false }
    }
    func done(_ p: RemoteFilesPanel) {
        p.transfers.forEach { p.cancel($0) }
        p.stop()
    }
    for dark in [true, false] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        for width in [320, 240, 520] {
            let (p, window) = await panel(width: CGFloat(width), dark: dark, session: true)
            shoot(p, "files-\(dark ? "dark" : "light")-\(width).png")
            done(p)
            window.contentView = nil
        }
    }
    NSApp.appearance = NSAppearance(named: .darkAqua)
    let (empty, window) = await panel(width: 320, dark: true, session: false)
    empty.follow(nil, paneID: nil)
    shoot(empty, "files-dark-empty.png")
    window.contentView = nil
    NSApp.appearance = NSAppearance(named: .darkAqua)
    let (rail, railWindow) = await panel(width: RemoteFilesPanel.railWidth, dark: true, session: false)
    rail.setCollapsed(true)
    shoot(rail, "files-dark-collapsed.png")
    railWindow.contentView = nil
    NSApp.appearance = nil
    return ok ? 0 : 1
}
