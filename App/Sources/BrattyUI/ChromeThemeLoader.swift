import AppKit
import BrattyTerminal
import BrattyTokens

// Reads the active theme's Ghostty file (and Bratty's color overrides) into the chrome palettes,
// and redraws every window when they change.

enum ChromeThemeLoader {
    // internal: `--theme` checks every theme file through it.
    /// The colors of one `key = value` block, later lines winning, into `s`.
    static func apply(_ lines: [String], to s: inout [String: UInt32]) {
        for raw in lines {
            let parts = raw.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            var key = parts[0], value = parts[1]
            if key == "palette" {
                let kv = value.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard kv.count == 2, let i = Int(kv[0]) else { continue }
                key = "palette.\(i)"
                value = kv[1]
            }
            var hex = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if hex.hasPrefix("#") { hex.removeFirst() }
            if hex.count == 6, let v = UInt32(hex, radix: 16) { s[key] = v }
        }
    }

    /// A bundled or user theme by name, or a theme file by path.
    static func text(of theme: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let urls: [URL] = theme.hasPrefix("/") || theme.hasPrefix("~")
            ? [URL(fileURLWithPath: (theme as NSString).expandingTildeInPath)]
            : ([home.appendingPathComponent(".config/ghostty/themes")] + ThemePalette.themeDirs).map { $0.appendingPathComponent(theme) }
        return urls.lazy.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.first
    }

    static func palette(theme: String, overrides: [String]) -> BrattyTokens.ChromePalette? {
        var v: [String: UInt32] = [:]
        if let text = text(of: theme) { apply(text.split(whereSeparator: \.isNewline).map(String.init), to: &v) }
        apply(overrides, to: &v)
        guard let bg = v["background"], let fg = v["foreground"] else { return nil }
        let ansi = Dictionary(uniqueKeysWithValues: (0..<16).compactMap { i in v["palette.\(i)"].map { (i, $0) } })
        return .init(.init(background: bg, foreground: fg, ansi: ansi,
                           selection: v["selection-background"], cursor: v["cursor-color"]))
    }

    /// Both sides of the configured theme. `extra`: lines loaded last (theme preview).
    static func current(extra: [String] = []) -> (light: BrattyTokens.ChromePalette?, dark: BrattyTokens.ChromePalette?) {
        let spec = BrattyThemes.parse(BrattyConfig.value(of: "theme", extra: extra) ?? BrattyConfig.defaultTheme)
        var overrides = TerminalColors.singleKeys.compactMap { k in BrattyConfig.value(of: k, extra: extra).map { "\(k) = \($0)" } }
        overrides += TerminalColors.lines("palette").map { "palette = \($0)" } + extra.filter { !$0.hasPrefix("theme") }
        return (palette(theme: spec.light, overrides: overrides), palette(theme: spec.dark, overrides: overrides))
    }
}

/// One theme for both sides forced the app's appearance to its lightness.
@MainActor private var themeForcedAppearance = false

extension BrattyController {
    /// The appearance a single theme dictates; nil: light and dark differ, the setting decides.
    var themeAppearance: NSAppearance? {
        let themes = BrattyTokens.ChromeTheme.shared
        guard let l = themes.palette(dark: false), l == themes.palette(dark: true) else { return nil }
        return NSAppearance(named: l.isDark ? .darkAqua : .aqua)
    }

    /// Follow the configured theme; every open window redraws when it changed.
    public func refreshChromeTheme(extra: [String] = []) {
        let p = ChromeThemeLoader.current(extra: extra)
        guard BrattyTokens.ChromeTheme.shared.replace(light: p.light, dark: p.dark) else { return }
        if themeAppearance != nil || themeForcedAppearance {
            themeForcedAppearance = themeAppearance != nil
            applyAppearance()
        }
        guard root != nil else { return }
        applyColorChange()
        // Layer colors are set on appearance changes: flip each window's appearance and back.
        for w in NSApp.windows {
            let own = w.appearance
            let dark = w.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            w.appearance = NSAppearance(named: dark ? .aqua : .darkAqua)
            w.appearance = own
        }
    }
}
