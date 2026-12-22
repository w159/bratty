import AppKit
import BrattyTerminal
import BrattyTokens

private typealias T = BrattyTokens

/// Re-runs the sidebar look when the appearance flips: an overridden sidebar color differs per side.
@MainActor private var appearanceWatch: NSKeyValueObservation?

// Theme, font and appearance (set from the Settings window): theme and font write Bratty's config
// (`~/.config/bratty/config`, Ghostty syntax) and reload it into every surface. Appearance and the
// sidebar look are Bratty's own settings.

public enum BrattyThemes {
    /// Light / dark pairs from the bundled set (Resources/themes, Ghostty's theme files).
    public static let pairs: [(name: String, light: String, dark: String)] = [
        ("Nord", "Nord Light", "Nord"),
        ("Catppuccin", "Catppuccin Latte", "Catppuccin Mocha"),
        ("Tokyo Night", "TokyoNight Day", "TokyoNight"),
        ("Gruvbox", "Gruvbox Light", "Gruvbox Dark"),
        ("Solarized", "iTerm2 Solarized Light", "iTerm2 Solarized Dark"),
        ("One", "Atom One Light", "Atom One Dark"),
        ("Rosé Pine", "Rose Pine Dawn", "Rose Pine"),
        ("Kanagawa", "Kanagawa Lotus", "Kanagawa Wave"),
        ("Everforest", "Everforest Light Med", "Everforest Dark Med"),
        ("GitHub", "GitHub Light Default", "GitHub Dark Default"),
        ("Ayu", "Ayu Light", "Ayu"),
        ("Dracula", "Dracula", "Dracula"),
        ("Tokyo Night Moon", "TokyoNight Day", "TokyoNight Moon"),
        ("Rosé Pine Moon", "Rose Pine Dawn", "Rose Pine Moon"),
        ("Kanagawa Dragon", "Kanagawa Lotus", "Kanagawa Dragon"),
        ("Everforest Hard", "Everforest Light Med", "Everforest Dark Hard"),
        ("GitHub Dimmed", "GitHub Light Default", "GitHub Dark Dimmed"),
        ("Ayu Mirage", "Ayu Light", "Ayu Mirage"),
        ("Nightfox", "Dayfox", "Nightfox"),
        ("Flexoki", "Flexoki Light", "Flexoki Dark"),
        ("Iceberg", "Iceberg Light", "Iceberg Dark"),
        ("Melange", "Melange Light", "Melange Dark"),
        ("Zenwritten", "Zenwritten Light", "Zenwritten Dark"),
    ]
    public static let light = ["Nord Light", "Catppuccin Latte", "TokyoNight Day", "Gruvbox Light", "iTerm2 Solarized Light",
                               "Atom One Light", "Rose Pine Dawn", "Kanagawa Lotus", "Everforest Light Med",
                               "GitHub Light Default", "Ayu Light", "Dayfox", "Flexoki Light", "Iceberg Light",
                               "Melange Light", "Zenwritten Light"]
    public static let dark = ["Bratty Graphite", "Bratty Midnight", "Bratty Ember",
                              "Nord", "Catppuccin Mocha", "Catppuccin Macchiato", "Catppuccin Frappe", "TokyoNight",
                              "TokyoNight Storm", "TokyoNight Moon", "Dracula", "Gruvbox Dark", "Gruvbox Material Dark",
                              "iTerm2 Solarized Dark", "Atom One Dark", "OneDark-Pro", "Dark Modern", "Rose Pine", "Rose Pine Moon",
                              "Kanagawa Wave", "Kanagawa Dragon", "Everforest Dark Med", "Everforest Dark Hard",
                              "GitHub Dark Default", "GitHub Dark Dimmed", "Ayu", "Ayu Mirage", "Vesper", "Poimandres",
                              "Carbonfox", "Nightfox", "Duskfox", "Terafox", "Oxocarbon", "Flexoki Dark", "Night Owl",
                              "Melange Dark", "Moonfly", "Nightfly", "Bamboo", "Cyberdream", "Iceberg Dark", "Mellow",
                              "Zenwritten Dark", "Horizon", "Jellybeans", "Sonokai", "Srcery", "Aura", "Embark", "Snazzy",
                              "Challenger Deep"]
    /// Every bundled theme name.
    public static var all: [String] { Array(Set(light + dark)).sorted() }

    /// `theme = light:X,dark:Y` (or one theme for both).
    public static func spec(light: String, dark: String) -> String { light == dark ? light : "light:\(light),dark:\(dark)" }

    /// (light, dark) of a theme spec.
    public static func parse(_ spec: String) -> (light: String, dark: String) {
        var l: String?, d: String?
        for part in spec.split(separator: ",") {
            let t = part.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("light:") { l = String(t.dropFirst(6)) } else if t.hasPrefix("dark:") { d = String(t.dropFirst(5)) }
        }
        if l == nil, d == nil { return (spec, spec) }
        return (l ?? d!, d ?? l!)
    }

    public static var current: String { BrattyConfig.value(of: "theme") ?? BrattyConfig.defaultTheme }
}

public enum BrattyFonts {
    /// Ghostty's embedded default face (always available to the terminal, not installed).
    public static let embedded = "JetBrains Mono"

    /// Installed fixed-pitch families, plus the bundled D2Coding and Ghostty's embedded face.
    public static func families() -> [String] {
        BrattyConfig.registerBundledFonts()
        let fm = NSFontManager.shared
        var out = Set(fm.availableFontFamilies.filter { family in
            guard let members = fm.availableMembers(ofFontFamily: family) else { return false }
            return members.contains { m in
                guard m.count > 3, let traits = (m[3] as? NSNumber)?.uintValue else { return false }
                return NSFontTraitMask(rawValue: traits).contains(.fixedPitchFontMask)
            }
        })
        out.insert(BrattyConfig.defaultFontFamily)
        out.insert(embedded)
        return out.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The chain with `family` as the primary face; fallbacks (a Nerd Font, …) stay behind it.
    public static func chain(choosing family: String, current: [String]) -> [String] {
        [family] + current.dropFirst().filter { $0 != family }
    }
}

extension BrattyController {
    // MARK: Apply

    /// Write `theme` to Bratty's config and reload every surface.
    public func applyTheme(_ spec: String) {
        do { try BrattyConfigFile().set("theme", [spec]) } catch { NSLog("bratty: writing the config failed: %@", "\(error)") }
        reloadTerminalConfig()
    }

    /// `font-family` primary, keeping the fallback chain (`font-family = ""` resets Ghostty's list first).
    public func applyFontFamily(_ family: String) {
        var current = BrattyConfig.fontFamilyChain()
        if current.isEmpty { current = [runtime.fontProfile == .korean ? BrattyConfig.defaultFontFamily : BrattyFonts.embedded] }
        let chain = BrattyFonts.chain(choosing: family, current: current)
        do { try BrattyConfigFile().set("font-family", ["\"\""] + chain) } catch { NSLog("bratty: writing the config failed: %@", "\(error)") }
        reloadTerminalConfig()
    }

    public var fontSize: Double { Double(BrattyConfig.value(of: "font-size") ?? "") ?? 13 }

    public func adjustFontSize(by delta: Double) {
        let size = min(max(fontSize + delta, 6), 48)
        do { try BrattyConfigFile().set("font-size", [size == size.rounded() ? "\(Int(size))" : "\(size)"]) } catch {
            NSLog("bratty: writing the config failed: %@", "\(error)")
        }
        reloadTerminalConfig()
    }

    /// Re-read Bratty's config (after a menu change or the cmux import), every surface follows.
    public func reloadTerminalConfig() {
        configReloads += 1
        runtime.reloadConfig()
        afterConfigReload()
    }

    func afterConfigReload() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.applySidebarLook()
                self.root.updateHeader()
                self.refreshPaneChrome()
                // Menu keys come from the Ghostty config: a `keybind` added or unbound since shows up now.
                self.buildMainMenu()
            }
        }
    }

    public func setAppearance(_ a: BrattySettings.Appearance) {
        settings.appearance = a
        applyAppearance()
    }

    func applyAppearance() {
        if let themed = themeAppearance {
            NSApp.appearance = themed
        } else {
        switch settings.appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        }
        applySidebarLook()
    }

    /// The tab bar on panes with one tab (setting; cmux's "Tab bar visibility").
    public func setTabBarWithOneTab(_ on: Bool) {
        settings.tabBarWithOneTab = on
        SplitNode.stripWithOneTab = on
        rebuildContent()
        focusCurrent()
    }

    public func setSidebarMatchesTerminal(_ on: Bool) {
        settings.sidebarMatchesTerminal = on
        applySidebarLook()
    }

    func applySidebarLook() {
        let match = settings.sidebarMatchesTerminal
            ? (model.selected?.focusedPane?.surface.terminalBackground ?? runtime.background) : nil
        root?.sidebarBackdrop.matchColor = match
        // Rows and the titlebar buttons on the terminal's (or the user's) color read like the content header.
        root?.sidebarHost.adoptAppearance(on: root?.sidebarBackdrop.readingColor)
        root?.updateClusterAppearance()
        rethemeContentTabs()
        if appearanceWatch == nil {
            appearanceWatch = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.applySidebarLook() } }
            }
        }
    }

    // MARK: Colors

    /// Set (nil: reset) one app color for one appearance.
    func setColorOverride(_ key: String, dark: Bool, hex: String?) {
        var all = settings.colorOverrides
        var sides = all[key] ?? [:]
        sides[dark ? "dark" : "light"] = hex
        all[key] = sides.isEmpty ? nil : sides
        settings.colorOverrides = all
        applyColorChange()
    }

    /// Every app color back to its token. Terminal colors live in the config file, where the user
    /// may have written them by hand: they reset only row by row.
    func resetAllColors() {
        settings.colorOverrides = [:]
        applyColorChange()
    }

    func applyColorChange() {
        applySidebarLook()
        root?.updateHeader()
        refreshPaneChrome()
        func redraw(_ v: NSView) {
            v.needsDisplay = true
            v.subviews.forEach(redraw)
        }
        for w in NSApp.windows { w.contentView.map(redraw) }
    }

    /// Set (nil: back to the theme) a terminal color: a config key, or `palette.N` for ANSI color N.
    func setTerminalColor(_ key: String, hex: String?) {
        if key.hasPrefix("palette.") {
            let index = String(key.dropFirst(8))
            var values = TerminalColors.lines("palette").filter { TerminalColors.paletteEntry($0).index != index }
            if let hex { values.append("\(index)=\(hex)") }
            writeConfig("palette", values)
        } else {
            writeConfig(key, hex.map { [$0] } ?? [])
        }
        reloadTerminalConfig()
    }

    private func writeConfig(_ key: String, _ values: [String]) {
        do { try BrattyConfigFile().set(key, values) } catch { NSLog("bratty: writing the config failed: %@", "\(error)") }
    }
}

extension SidebarBackdrop {
    /// The solid color sidebar text has to read on: the terminal's when the sidebar matches it,
    /// else the user's sidebar color for the current appearance; nil: the Nord surface.
    var readingColor: NSColor? {
        if let matchColor { return matchColor }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let o = T.ColorOverrides.shared["sidebar"]
        return (dark ? o?.dark : o?.light).map { TerminalColors.color($0) }
    }
}

/// The terminal color keys Bratty's config file carries for the user (outside named blocks, which
/// `BrattyConfigFile.set` leaves alone).
enum TerminalColors {
    static let named: [(key: String, name: String)] = [
        ("background", "Background"), ("foreground", "Foreground"), ("cursor-color", "Cursor"),
        ("selection-background", "Selection background"), ("selection-foreground", "Selection foreground"),
    ]
    static var singleKeys: [String] { named.map(\.key) }

    static func color(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    /// The values of `key`'s lines.
    static func lines(_ key: String) -> [String] {
        var inBlock = false
        var out: [String] = []
        for line in BrattyConfigFile().text.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("# "), t.hasSuffix(" start") { inBlock = true }
            if t.hasPrefix("# "), t.hasSuffix(" end") { inBlock = false }
            guard !inBlock, !t.hasPrefix("#"), let eq = t.firstIndex(of: "="),
                  t[..<eq].trimmingCharacters(in: .whitespaces) == key else { continue }
            out.append(t[t.index(after: eq)...].trimmingCharacters(in: .whitespaces))
        }
        return out
    }

    static func paletteEntry(_ value: String) -> (index: String, color: String) {
        let kv = value.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        return (kv.first ?? "", kv.count == 2 ? kv[1] : "")
    }

    /// What the file overrides now: key (or `palette.N`) -> color.
    static func current() -> [String: NSColor] {
        var out: [String: NSColor] = [:]
        for key in singleKeys { out[key] = lines(key).last.flatMap(ThemePalette.color) }
        for value in lines("palette") {
            let e = paletteEntry(value)
            out["palette.\(e.index)"] = ThemePalette.color(e.color)
        }
        return out
    }
}
