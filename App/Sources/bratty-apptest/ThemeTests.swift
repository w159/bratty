import AppKit
import BrattyTerminal
import BrattyTokens
import SwiftUI
@testable import BrattyUI

// --theme: the chrome follows the terminal theme. --theme-shots D: PNGs of the windows per theme.

private let themeFiles: [URL] = {
    var dirs = ThemePalette.themeDirs
    dirs.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/themes").standardized)
    let files = dirs.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
    return files.sorted { $0.path < $1.path }
}()

/// Files of other owners, and colors that are content (traffic lights, the user's own, previews).
private let scanSkipped: Set<String> = ["Nord.swift", "Snapshot.swift"]

@MainActor
func runTheme() async -> Int32 {
    let r = Report()
    r.section = "theme"
    var bad: [String] = [], count = 0
    for file in themeFiles {
        guard let p = ChromeThemeLoader.palette(theme: file.path, overrides: []) else { bad.append("\(file.lastPathComponent): unreadable"); continue }
        count += 1
        let roles: [(String, UInt32, Double)] = [
            ("primary", p.textPrimary, 4.5), ("secondary", p.textSecondary, 4.5), ("tertiary", p.textTertiary, 3),
            ("accent", p.accent, 4.5), ("link", p.link, 4.5), ("success", p.success, 3), ("warning", p.warning, 3),
            ("danger", p.danger, 3), ("info", p.info, 3), ("claude", p.agentClaude, 3), ("codex", p.agentCodex, 3),
        ] + p.chart.map { ("chart", $0, 3.0) }
        for (name, color, ratio) in roles {
            if let s = p.surfaces.first(where: { BrattyTokens.contrast(color, $0) < ratio }) {
                bad.append("\(file.lastPathComponent) \(name) \(String(format: "%.2f", BrattyTokens.contrast(color, s)))")
            }
        }
        if BrattyTokens.contrast(p.onAccent, p.accent) < 4.5 { bad.append("\(file.lastPathComponent) onAccent") }
        if BrattyTokens.contrast(p.onAccent, p.warning) < 4.5 { bad.append("\(file.lastPathComponent) onAccent on warning") }
        if BrattyTokens.contrast(p.onAccent, p.info) < 4.5 { bad.append("\(file.lastPathComponent) onAccent on info") }
    }
    r.check("every theme (\(count)) meets the contrast rules", count > 0 && bad.isEmpty, bad.prefix(8).joined(separator: "; "))

    let c = makeController()
    func theme(_ name: String) { try? BrattyConfigFile().set("theme", [name]); c.reloadTerminalConfig() }
    func window(_ dark: Bool) -> UInt32 { BrattyTokens.Colors.windowBackground.resolved(dark: dark).hex }
    theme("Dracula")
    r.check("Dracula: the window token is its background", window(true) == 0x282A36, String(window(true), radix: 16))
    r.check("one dark theme makes the app dark", NSApp.appearance?.name == .darkAqua)
    let drac = BrattyTokens.Colors.textPrimary.resolved(dark: true).hex
    theme("Gruvbox Dark")
    r.check("a theme change changes the tokens", window(true) == 0x282828 && BrattyTokens.Colors.textPrimary.resolved(dark: true).hex != drac,
            String(window(true), radix: 16))
    theme("light:Nord Light,dark:Nord")
    r.check("light and dark each take their theme", window(true) == 0x2E3440 && window(false) != window(true))
    try? BrattyConfigFile().set("background", ["#101010"]); c.reloadTerminalConfig()
    r.check("a background override carries over", window(true) == 0x101010)
    try? BrattyConfigFile().set("background", [])

    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("..").standardized
    let forbidden = try! NSRegularExpression(pattern: #"Nord\.nord|NSColor\.(white|black|gray|system\w+|\w+Color)\b|Color\.(white|black|red|green|blue|orange|yellow|gray|primary|secondary|accentColor)\b|foregroundStyle\(\.(secondary|primary|tertiary|white|black|red|orange)\)|\.(controlAccentColor|windowBackgroundColor|controlBackgroundColor|textBackgroundColor|separatorColor|labelColor|secondaryLabelColor|tertiaryLabelColor)\b"#)
    var hits: [String] = []
    for module in ["BrattyUI", "BrattyTerminal"] {
        let dir = sources.appendingPathComponent(module)
        for name in ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() where name.hasSuffix(".swift") && !scanSkipped.contains(name) {
            let text = (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? ""
            for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let line = String(line)
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                if forbidden.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil { hits.append("\(name):\(i + 1)") }
            }
        }
    }
    r.check("no fixed or system color in view files", hits.isEmpty, hits.prefix(20).joined(separator: " "))
    print("theme: \(r.passed) passed, \(r.failed) failed")
    return r.failed == 0 ? 0 : 1
}

@MainActor
func runThemeShots(_ dir: URL) async -> Int32 {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let c = makeController()
    func shoot<V: View>(_ view: V, _ name: String, _ size: NSSize) async {
        let v = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        let w = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                         styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = v
        await sleepMs(500)
        v.layoutSubtreeIfNeeded()
        if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.effectiveAppearance.performAsCurrentDrawingAppearance { v.cacheDisplay(in: v.bounds, to: rep) }
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
        }
        w.contentView = nil
        w.close()
    }
    c.openSettings()
    c.openDashboard()
    for name in ["Dracula", "Gruvbox Dark", "TokyoNight", "Rose Pine", "Everforest Dark Med", "GitHub Light Default"] {
        try? BrattyConfigFile().set("theme", [name])
        c.reloadTerminalConfig()
        await sleepMs(700)
        let slug = name.replacingOccurrences(of: " ", with: "-")
        try? c.snapshotPNG(to: dir.appendingPathComponent("\(slug)-main.png"), scale: 1)
        if let m = c.settingsModel { m.reload(); await shoot(SettingsShotFrame(tab: .appearance, model: m), "\(slug)-settings", SettingsRootView.defaultSize) }
        if let m = c.dashboardModel { await shoot(DashboardRootView(model: m), "\(slug)-dashboard", NSSize(width: 1200, height: 780)) }
        await shoot(AgentSetupView(model: AgentSetupModel()), "\(slug)-agent-setup", NSSize(width: 1200, height: 780))
    }
    print("theme shots: \(dir.path)")
    return 0
}
