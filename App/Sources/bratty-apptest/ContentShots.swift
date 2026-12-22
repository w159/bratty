import AppKit
import WebKit
@testable import BrattyUI

// `bratty-apptest --content-shots <dir>`: the browser tab, editor and markdown preview in a neutral
// dark, a blue dark, a warm dark and a light theme (written to the temp config). No window shown.

private let samplePage = """
<!doctype html><title>Release notes</title>
<style>:root{color-scheme:light dark}body{font:15px -apple-system;margin:32px;max-width:40em}</style>
<h1>Release notes</h1><p>The page follows the theme through prefers-color-scheme.</p>
"""

private let sampleScript = """
#!/bin/sh
# Deploy the app to the build host.
set -eu

APP=/srv/app
BRANCH=${1:-main}
RETRIES=3

for i in 1 2 3; do
  if [ "$i" -le "$RETRIES" ]; then
    echo "step $i: deploying $BRANCH to $APP"  # trailing note
  fi
done
"""

private let sampleNotes = """
# Summary

The node check **failed** on claude-code: Context Mode needs Node `24.15.0` or newer. See [the runbook](https://example.com/runbook) before upgrading, then run the doctor again to confirm the fix on every machine.

## Report

| Check | Status | Detail |
|---|---|---|
| D1 version | WARN | 2.2.20 installed, update available |
| D2 node | FAIL | Context Mode needs Node 24.15.0 or newer; you have v22.22.3 |

1. Upgrade Node
2. Run the doctor
   - with `--dry-run` first

```
nvm install 24
ctx doctor
```

> Never upgrade on a Friday.
"""

@MainActor
func runContentShots(_ dir: URL) async -> Int32 {
    let c = makeController()
    defer { c.shutdown() }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let terminal = c.model.selected!.focusedPane!
    _ = await sinks.waitReady(terminal.id)
    let fs = EditorFS()
    fs.set("deploy.sh", sampleScript)
    fs.set("notes.md", sampleNotes)
    var ok = true

    func shoot(_ view: NSView, _ name: String, web: WKWebView? = nil) async {
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        view.display()
        let size = view.bounds.size
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        view.effectiveAppearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: rep) }
        // cacheDisplay leaves a web view blank: WebKit's own snapshot goes into its frame.
        if let web, !web.isHidden, let image = try? await web.takeSnapshot(configuration: nil) {
            var f = web.convert(web.bounds, to: view)
            if view.isFlipped { f.origin.y = size.height - f.maxY }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: f)
            NSGraphicsContext.restoreGraphicsState()
        }
        do { try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name)) }
        catch { print("FAIL  [content-shots] \(error)"); ok = false }
    }

    let themes = [("neutral", "GitHub Dark Default"), ("blue", "TokyoNight"), ("warm", "Gruvbox Dark"), ("light", "GitHub Light Default")]
    for (tag, theme) in themes {
        c.applyTheme(theme)
        NSApp.appearance = NSAppearance(named: tag == "light" ? .aqua : .darkAqua)
        await sleepMs(300)
        c.selectTab(terminal)
        await sleepMs(100)

        guard let tab = c.openBrowserTab(), let browser = tab.content as? BrowserTab, let web = browser.webView else { return 1 }
        let view = browser.browserView
        await sleepMs(300)
        view.start.show(servers: [.init(port: 3000, name: "node"), .init(port: 8000, name: "python")],
                        recent: [(URL(string: "https://developer.apple.com/documentation/appkit")!, "AppKit documentation")])
        await shoot(tab.view, "start-\(tag).png")
        c.window.makeFirstResponder(web)
        web.loadHTMLString(samplePage, baseURL: URL(string: "https://example.com/releases/1.0"))
        _ = await waitFor(10) { browser.title == "Release notes" && !web.isLoading }
        await sleepMs(500)
        view.showFind(true)
        await shoot(tab.view, "browser-\(tag).png", web: web)
        view.showFind(false)
        browser.showProblem("Could not connect to the server.", for: URL(string: "http://localhost:4000/")!)
        await shoot(tab.view, "error-\(tag).png")
        c.closePane(tab)

        for (name, mode, shot) in [("deploy.sh", EditorRootView.Mode.edit, "editor"), ("notes.md", .preview, "preview"),
                                   ("notes.md", .split, "split")] {
            c.selectTab(terminal)
            let background = terminal.surface.terminalBackground ?? c.runtime.background ?? .black
            let editor = RemoteEditor(fileSystem: fs, path: "/home/me/\(name)", stateDir: paths.stateDir,
                                      font: .monospacedSystemFont(ofSize: 13, weight: .regular), background: background)
            guard let tab = c.openContentTab(editor, in: terminal) else { ok = false; continue }
            editor.load()
            _ = await waitFor { editor.state != .loading }
            editor.setMode(mode)
            editor.textView.setSelectedRange(NSRange(location: min(60, (editor.textView.string as NSString).length), length: 0))
            await sleepMs(200)
            editor.setMode(mode)
            await shoot(tab.view, "\(shot)-\(tag).png")
            c.closePane(tab)
        }
    }
    NSApp.appearance = nil
    print("content shots in \(dir.path)")
    return ok ? 0 : 1
}
