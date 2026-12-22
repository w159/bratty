import AppKit
import CryptoKit
import GhosttyKit
import BrattyTerminal
import BrattyTokens
import SwiftUI
@testable import BrattyUI

// `bratty-apptest --settings`: the Settings window (themes, font, notifications, general), Bratty's
// config file and its live reload, and the cmux import from fixture cmux files (a temp HOME-like
// dir: cmux's real files are never read). apptest.sh points BRATTY_CONFIG_FILE at a temp file.

@MainActor
func configFloat(_ cfg: ghostty_config_t?, _ key: String) -> Double? {
    guard let cfg else { return nil }
    var v: Float = 0
    return ghostty_config_get(cfg, &v, key, UInt(key.lengthOfBytes(using: .utf8))) ? Double(v) : nil
}

@MainActor
func configBackground(_ cfg: ghostty_config_t?) -> String? {
    guard let cfg else { return nil }
    var c = ghostty_config_color_s()
    let key = "background"
    guard ghostty_config_get(cfg, &c, key, UInt(key.lengthOfBytes(using: .utf8))) else { return nil }
    return String(format: "#%02x%02x%02x", c.r, c.g, c.b)
}

func hexOf(_ c: NSColor) -> String {
    let s = c.usingColorSpace(.sRGB)!
    return String(format: "#%02x%02x%02x", Int(round(s.redComponent * 255)), Int(round(s.greenComponent * 255)), Int(round(s.blueComponent * 255)))
}

func sha(_ url: URL) -> String {
    guard let d = try? Data(contentsOf: url) else { return "missing" }
    return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
}

/// A cmux setup in `home` (paths as cmux uses them under a real HOME).
func writeCmuxFixture(_ home: URL) -> (sid: String, files: [URL]) {
    let fm = FileManager.default
    let src = CmuxSources(home: home)
    for u in src.allFiles { try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true) }
    try? """
    # cmux themes start
    theme = light:Nord Light,dark:Dracula
    # cmux themes end

    # 주 폰트: D2Coding. 뒤는 아이콘용 폴백.
    font-family = D2Coding
    font-family = Pravka Nerd Font Mono
    font-size = 15
    cursor-style = bar
    macos-titlebar-style = tabs
    keybind = super+k=clear_screen
    """.write(to: src.ghosttyConfig, atomically: true, encoding: .utf8)
    try? """
    {
      "$schema": "https://example.invalid/cmux-settings.schema.json", // a URL in a string stays
      "schemaVersion": 1,
      /* block comment */
      "app": { "appearance": "dark", "warnBeforeQuit": false, "minimalMode": true, },
      "sidebarAppearance": { "matchTerminalBackground": true },
      "notifications": { "sound": "Glass", "dockBadge": true, "unreadPaneRing": false, "paneFlash": false, },
      "shortcuts": { "bindings": { "toggleSidebar": "cmd+b", "splitRight": "cmd+opt+d", "browserBack": "cmd+[", }, },
      // "app": { "appearance": "system" },
    }
    """.write(to: src.settingsFiles[0], atomically: true, encoding: .utf8)
    try? #"{ "app": { "appearance": "light", "preferredEditor": "zed" } }"#.write(to: src.settingsFiles[1], atomically: true, encoding: .utf8)
    let sid = "0a1b2c3d-1111-4222-8333-444455556666"
    let custom = ##"{"entries":{"WS-2":{"customization":{"customTitle":{"value":{"_0":"build"}},"customColor":{"value":{"_0":"#C0392B"}}}}}}"##
    let geo = #"{"frame":{"x":40,"y":60,"width":1100,"height":700},"version":2}"#
    let plist: [String: Any] = ["appearanceMode": "light", "sidebarMatchTerminalBackground": 0,
                                "workspaceCustomizations.v2": Data(custom.utf8), "cmux.session.lastWindowGeometry.v2": Data(geo.utf8)]
    try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: src.defaultsPlist)
    func panel(_ id: String, _ dir: String, claude: Bool = false) -> [String: Any] {
        var t: [String: Any] = ["workingDirectory": dir]
        if claude { t["agent"] = ["kind": "claude", "sessionId": sid, "permissionMode": "auto"] }
        return ["id": id, "type": "terminal", "directory": dir, "title": "t-\(id)", "terminal": t]
    }
    let session: [String: Any] = ["version": 1, "windows": [[
        "frame": ["x": 0, "y": 0, "width": 900, "height": 600],
        "sidebar": ["isVisible": true, "width": 236],
        "tabManager": ["selectedWorkspaceIndex": 0, "workspaces": [
            ["workspaceId": "WS-1", "customTitle": "auth fix", "currentDirectory": "/tmp",
             "layout": ["type": "pane", "pane": ["panelIds": ["P1"], "selectedPanelId": "P1"]],
             "panels": [panel("P1", "/tmp", claude: true)]],
            ["workspaceId": "WS-2", "currentDirectory": "/usr", "customTitle": "build",
             "layout": ["type": "split", "split": ["orientation": "horizontal", "dividerPosition": 0.3,
                                                   "first": ["type": "pane", "pane": ["panelIds": ["P2"]]],
                                                   "second": ["type": "split", "split": ["orientation": "vertical",
                                                       "first": ["type": "pane", "pane": ["panelIds": ["P3"]]],
                                                       "second": ["type": "pane", "pane": ["panelIds": ["P4"]]]]]]],
             "panels": [panel("P2", "/usr"), panel("P3", "/usr/bin"), panel("P4", "/tmp")]],
            ["workspaceId": "WS-3", "currentDirectory": "/tmp",
             "layout": ["type": "pane", "pane": ["panelIds": ["P5"]]], "panels": [panel("P5", "/tmp")]],
        ]],
    ]]]
    try? JSONSerialization.data(withJSONObject: session).write(to: src.session)
    return (sid, src.allFiles)
}

@MainActor
func runSettings() async -> Int32 {
    let r = Report()
    // Hermetic: the user's Ghostty config (its theme, font, term) must not decide these checks.
    setenv("BRATTY_IGNORE_GHOSTTY_CONFIG", "1", 1)
    let c = makeController()
    let cfgURL = BrattyConfig.configFile
    r.section = "config"
    // Checked again right before the first delete and write of this file.
    let problem = unsafeHarnessPath()
    r.check("Bratty's config is the temp file (BRATTY_CONFIG_FILE), never ~/.config/bratty", problem == nil, problem ?? cfgURL.path)
    guard problem == nil else { return 2 }
    try? FileManager.default.removeItem(at: cfgURL)
    c.openConfigFile()
    let header = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
    r.check("Open config file creates it with a helpful commented header (never blank)",
            header.hasPrefix("# Bratty config") && header.contains("theme = light:Nord Light,dark:Nord"), header)
    try? (header + "cursor-style = bar\n# my note\n").write(to: cfgURL, atomically: true, encoding: .utf8)
    c.openConfigFile()
    r.check("…and leaves an existing file alone", ((try? String(contentsOf: cfgURL, encoding: .utf8)) ?? "").contains("# my note"))

    // ------------------------------------------------------------------ themes
    r.section = "themes"
    let themesDir = URL(fileURLWithPath: env["GHOSTTY_RESOURCES_DIR"]!).appendingPathComponent("themes")
    var unresolved: [String] = []
    for name in BrattyThemes.all {
        guard FileManager.default.fileExists(atPath: themesDir.appendingPathComponent(name).path), let pal = ThemePalette.load(name),
              let cfg = BrattyConfig.load(fontProfile: .korean, overrides: ["theme = \(name)"]) else { unresolved.append(name); continue }
        if ghostty_config_diagnostics_count(cfg) != 0 || configBackground(cfg) != hexOf(pal.background) { unresolved.append(name) }
        ghostty_config_free(cfg)
    }
    r.check("all \(BrattyThemes.all.count) bundled themes resolve in libghostty (background = the theme file's)", unresolved.isEmpty && BrattyThemes.all.count >= 20,
            "\(unresolved)")
    let bundleBytes = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Resources/themes").standardized, includingPropertiesForKeys: [.fileSizeKey]))?
        .reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) } ?? -1
    print("INFO  [themes] \(BrattyThemes.all.count + 0) themes, \(bundleBytes) bytes")
    r.check("the bundled themes are well under 1MB", bundleBytes > 0 && bundleBytes < 100_000, "\(bundleBytes)")
    r.check("every light/dark pair names bundled themes", BrattyThemes.pairs.allSatisfy { BrattyThemes.all.contains($0.light) && BrattyThemes.all.contains($0.dark) })

    let loaded = BrattyThemes.all.map { ($0, ThemePalette.load($0)) }
    let incomplete = loaded.filter { $0.1?.ansi.count != 16 }.map(\.0)
    r.check("every theme file parses with 16 colors, a background and a foreground", incomplete.isEmpty, "\(incomplete)")
    r.check("theme names are unique", (BrattyThemes.light + BrattyThemes.dark).count == BrattyThemes.all.count)
    // Below 7:1 in the source's own values (THIRD_PARTY_NOTICES.md).
    let sourceLow: Set<String> = ["iTerm2 Solarized Dark", "OneDark-Pro"]
    let dim = BrattyThemes.dark.filter { n in
        !sourceLow.contains(n) && ThemePalette.load(n).map { ThemeFilter.contrast($0.background, $0.foreground) >= 7 } != true
    }
    r.check("dark themes: foreground contrast at least 7:1", dim.isEmpty, "\(dim)")
    let unfiltered = ThemeFilter.allCases.filter { f in !loaded.contains { $0.1.map(f.matches) == true } }
    r.check("every gallery filter matches some theme", unfiltered.isEmpty, "\(unfiltered)")
    let unpreviewed = try? String(contentsOf: cfgURL, encoding: .utf8)
    c.previewTheme("Dracula")
    let previewed = c.runtime.background.map(hexOf)
    c.previewTheme(nil)
    r.check("a theme preview shows without writing the config, and is undone",
            previewed == "#282a36" && c.runtime.background.map(hexOf) != "#282a36" && unpreviewed == (try? String(contentsOf: cfgURL, encoding: .utf8)),
            previewed ?? "nil")
    // ------------------------------------------------------------------ Settings window
    r.section = "settings window"
    c.openSettings()
    let sw = c.settingsWindow
    let titles = SettingsTab.allCases.map(\.title)
    r.check("⌘, builds the Settings window with its ten sections", sw != nil && titles == ["Appearance", "Colors", "Font", "Panes & Tabs",
            "Notifications", "SSH & Remote", "Browser", "Agents","Privacy & Automation", "Import & Config"], "\(titles)")
    r.check("…resizable, about 900x640, at least 760x520, under a new autosave name",
            sw?.styleMask.contains(.resizable) == true && sw?.contentMinSize == NSSize(width: 760, height: 520)
            && SettingsRootView.defaultSize == NSSize(width: 900, height: 640) && sw?.frameAutosaveName == "bratty.settings.split",
            "\(String(describing: sw?.contentMinSize)) \(sw?.frameAutosaveName ?? "-")")
    r.check("…headless: never shown, never key", sw?.isVisible == false && sw?.isKeyWindow == false && !NSApp.isActive)
    r.check("Settings… in the app menu opens it (⌘,)", (NSApp.mainMenu?.items.first?.submenu?.items.first { $0.title == "Settings…" })?.action
            == #selector(BrattyController.openSettings))
    guard let m = c.settingsModel else { r.check("settings model", false); return finish(r, c) }
    r.check("first open: the current theme is selected (Nord Light / Nord)", m.lightTheme == "Nord Light" && m.darkTheme == "Nord")
    // "Allow agents to type into other panes": off by default, and the toggle writes the defaults key.
    r.check("cross-pane send: off by default (model, defaults, controller)",
            !m.allowCrossPaneSend && !c.defaults.bool(forKey: "allowCrossPaneSend") && !c.allowCrossPaneSend)
    m.setAllowCrossPaneSend(true)
    r.check("cross-pane send: the toggle writes the allowCrossPaneSend defaults key (on)",
            c.defaults.object(forKey: "allowCrossPaneSend") as? Bool == true && c.allowCrossPaneSend)
    m.setAllowCrossPaneSend(false)
    r.check("cross-pane send: switching it off writes false", c.defaults.object(forKey: "allowCrossPaneSend") as? Bool == false
            && !c.allowCrossPaneSend)
    // The four settings that default to today's behavior: the model shows the default, a change writes settings.plist.
    r.check("new settings: defaults (redraw Balanced, hide secrets off, Keep ANTHROPIC_API_KEY, Ghostty off, warn Off)",
            m.drawRate == .balanced && !m.hideSecrets && m.secretsKeep == "ANTHROPIC_API_KEY" && !m.reportAsGhostty && m.contextWarnAt == 0
            && c.settings.drawRate == .balanced && !c.settings.hideSecrets && !c.settings.reportAsGhostty && c.settings.contextWarnAt == 0)
    func saved(_ key: String) -> Any? {
        (try? Data(contentsOf: c.settings.url)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }?[key]
    }
    m.setDrawRate(.saving); m.setHideSecrets(true); m.setSecretsKeep("A_KEY,B_TOKEN"); m.setContextWarnAt(150_000)
    r.check("new settings: each control writes its key (drawRate, hideSecrets, secretsKeep, contextWarnAt)",
            saved("drawRate") as? String == "saving" && saved("hideSecrets") as? Bool == true
            && saved("secretsKeep") as? String == "A_KEY,B_TOKEN" && saved("contextWarnAt") as? Int == 150_000)
    m.setReportAsGhostty(true)
    r.check("new settings: Report as Ghostty writes reportAsGhostty and the config loader follows",
            saved("reportAsGhostty") as? Bool == true && BrattyConfig.reportAsGhostty)
    let forced = "term = xterm-256color"
    func planTerm(ghostty: Bool, userTerm: Bool) -> [String] {
        BrattyConfig.plan(fontProfile: .default, userSets: { userTerm && $0 == "term" }, reportAsGhostty: ghostty).beforeUser.filter { $0.hasPrefix("term") }
    }
    r.check("report as Ghostty: off forces term = xterm-256color, on does not, and a user's term wins in both (no line from Bratty)",
            planTerm(ghostty: false, userTerm: false) == [forced] && planTerm(ghostty: true, userTerm: false).isEmpty
            && planTerm(ghostty: false, userTerm: true).isEmpty && planTerm(ghostty: true, userTerm: true).isEmpty)
    m.setDrawRate(.balanced); m.setHideSecrets(false); m.setSecretsKeep("ANTHROPIC_API_KEY"); m.setContextWarnAt(0); m.setReportAsGhostty(false)
    r.check("new settings: back to the defaults",
            saved("drawRate") as? String == "balanced" && saved("hideSecrets") as? Bool == false && saved("contextWarnAt") as? Int == 0
            && saved("reportAsGhostty") as? Bool == false && !BrattyConfig.reportAsGhostty && Pane.contextWarnAt == 0)
    r.check("a theme given as a file path shows only its file name (#7)",
            SettingsModel.themeLabel("/Users/woo/.config/ghostty/themes/Concoctis-Dark-Soft") == "Concoctis-Dark-Soft"
            && SettingsModel.themeLabel("Nord") == "Nord"
            && SettingsModel.themeLabel(String(repeating: "x", count: 80)).count == 24)
    let reloads0 = c.configReloads
    m.galleryDark = true
    m.chooseTheme("Dracula")
    m.galleryDark = false
    m.chooseTheme("Catppuccin Latte")
    let text1 = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
    r.check("clicking theme cards writes theme = light:Catppuccin Latte,dark:Dracula", text1.contains("theme = light:Catppuccin Latte,dark:Dracula")
            && text1.components(separatedBy: "\ntheme =").count == 2, text1)
    r.check("…keeping the other lines and comments", text1.contains("cursor-style = bar") && text1.contains("# my note") && text1.hasPrefix("# Bratty config"))
    r.check("…and reloads every pane (2 reloads)", c.configReloads == reloads0 + 2)
    m.galleryDark = true; m.chooseTheme("Dracula"); m.galleryDark = false; m.chooseTheme("Dracula")
    r.check("the new theme is live: libghostty's background is Dracula's", c.runtime.background.map(hexOf) == "#282a36"
            && configBackground(c.runtime.config) == "#282a36", c.runtime.background.map(hexOf) ?? "nil")
    let p1 = c.model.selected!.panes[0]
    _ = await waitFor(2) { p1.surface.terminalBackground.map(hexOf) == "#282a36" }
    r.check("…the open pane follows (CONFIG_CHANGE), no restart", p1.surface.terminalBackground.map(hexOf) == "#282a36",
            p1.surface.terminalBackground.map(hexOf) ?? "nil")
    m.chooseTheme("Nord Light"); m.galleryDark = true; m.chooseTheme("Nord")

    await checkSettingsSections(r, m)

    r.section = "app icon"
    await checkAppIcons(r, c, m)

    r.section = "font"
    let fams = BrattyFonts.families()
    let notFixed = fams.filter { f in
        guard f != BrattyFonts.embedded, let font = NSFontManager.shared.font(withFamily: f, traits: [], weight: 5, size: 12) else { return false }
        return !font.isFixedPitch && !font.fontDescriptor.symbolicTraits.contains(.monoSpace)
            && !(NSFontManager.shared.availableMembers(ofFontFamily: f) ?? []).contains { (($0[3] as? NSNumber)?.uintValue ?? 0) & NSFontTraitMask.fixedPitchFontMask.rawValue != 0 }
    }
    r.check("the font list has only fixed-pitch families (\(fams.count)), plus D2Coding and JetBrains Mono",
            notFixed.isEmpty && fams.contains("D2Coding") && fams.contains("JetBrains Mono") && !fams.contains("Helvetica") && !fams.contains("Helvetica Neue"),
            "\(notFixed)")
    try? BrattyConfigFile().set("font-family", ["\"\"", "D2Coding", "Pravka Nerd Font Mono"])
    m.reload()
    r.check("the picker shows the chain: D2Coding + Pravka Nerd Font Mono", m.fontFamily == "D2Coding" && m.fallbacks == ["Pravka Nerd Font Mono"])
    let reloads1 = c.configReloads
    m.chooseFont("Menlo")
    r.check("choosing Menlo keeps the Nerd Font fallback", BrattyConfig.fontFamilyChain() == ["Menlo", "Pravka Nerd Font Mono"]
            && c.configReloads == reloads1 + 1, "\(BrattyConfig.fontFamilyChain())")
    m.addFallback("D2Coding")
    r.check("Add Fallback appends (D2Coding for Hangul)", BrattyConfig.fontFamilyChain() == ["Menlo", "Pravka Nerd Font Mono", "D2Coding"])
    m.removeFallback("Pravka Nerd Font Mono")
    r.check("…and − removes one", BrattyConfig.fontFamilyChain() == ["Menlo", "D2Coding"])
    r.check("the Hangul codepoint map stays (D2Coding for Hangul)", (BrattyConfig.load(fontProfile: .korean).map { _ in true } ?? false)
            && BrattyConfig.plan(fontProfile: .korean, userSets: { _ in true }).beforeUser.contains { $0.hasPrefix("font-codepoint-map = U+AC00-U+D7A3=D2Coding") })
    m.setFontSize(16)
    r.check("size 16 writes font-size = 16 and is live", ((try? String(contentsOf: cfgURL, encoding: .utf8)) ?? "").contains("font-size = 16")
            && configFloat(c.runtime.config, "font-size") == 16, "\(configFloat(c.runtime.config, "font-size") ?? -1)")
    r.check("the preview uses the font with its fallbacks as the cascade", m.previewFont(size: 13).fontDescriptor
        .object(forKey: .cascadeList).map { ($0 as? [NSFontDescriptor])?.count == 1 } ?? false)

    r.section = "settings"
    m.setAppearance(.dark)
    r.check("Appearance Dark sets the app's appearance", NSApp.appearance?.name == .darkAqua)
    m.setSidebarMatch(true)
    r.check("Sidebar matches the terminal background", c.root.sidebarBackdrop.matchColor != nil && c.root.sidebarBackdrop.material.isHidden)
    m.setSound("Glass"); m.setDockBadge(true); m.setUnreadRing(false); m.setWarnBeforeQuit(false)
    r.check("sound reaches the notifier", c.notifier.sound == "Glass")
    let relaunched = BrattySettings(url: paths.stateDir.appendingPathComponent("settings.plist"))
    r.check("settings survive a relaunch (read back from the state dir)", relaunched.appearance == .dark && relaunched.sidebarMatchesTerminal
            && relaunched.notificationSound == "Glass" && relaunched.dockBadge && !relaunched.unreadRing && !relaunched.warnBeforeQuit)
    r.check("…as do theme and font (Bratty's config)", BrattyThemes.current == "light:Nord Light,dark:Nord" && BrattyConfig.fontFamilyChain() == ["Menlo", "D2Coding"])
    r.check("Ask before quitting off: ⌘Q doesn't ask", c.shouldTerminate() == .terminateNow)
    m.setAppearance(.system)
    m.setSidebarMatch(false)
    m.setWarnBeforeQuit(true); m.setUnreadRing(true); m.setDockBadge(false); m.setSound("Off")
    r.check("Appearance System gives the system's back", NSApp.appearance == nil && c.root.sidebarBackdrop.matchColor == nil)

    checkColors(r, c, m, cfgURL)

    // ------------------------------------------------------------------ cmux import
    r.section = "cmux import"
    r.check("JSONC: line and block comments, trailing commas, // inside strings", {
        let o = JSONC.parse(#"{ "a": "http://x//y", /* c */ "b": [1, 2,], // tail"# + "\n" + #""c": {"d": true,},}"#) as? [String: Any]
        return o?["a"] as? String == "http://x//y" && (o?["b"] as? [Int]) == [1, 2] && ((o?["c"] as? [String: Any])?["d"] as? Bool) == true
    }())
    let empty = paths.stateDir.appendingPathComponent("no-cmux-home", isDirectory: true)
    try? FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
    r.check("no cmux on the machine: no first-launch offer", !c.shouldOfferCmuxImport(CmuxSources(home: empty)))
    r.check("…and this run never looks at the real cmux (BRATTY_CMUX_HOME)", CmuxSources.current.home.path != NSHomeDirectory())
    let home = paths.stateDir.appendingPathComponent("cmux-home", isDirectory: true)
    let (sid, files) = writeCmuxFixture(home)
    let before = files.map(sha)
    let src = CmuxSources(home: home)
    r.check("cmux found: the first launch offers the import", c.shouldOfferCmuxImport(src))
    let plan = CmuxImport.plan(src)
    r.check("look: theme, D2Coding + Nerd Font fallback, 15pt, other keys", plan.configLines.contains("theme = light:Nord Light,dark:Dracula")
            && plan.configLines.contains("font-family = \"\"") && plan.configLines.contains("font-family = Pravka Nerd Font Mono")
            && plan.configLines.contains("font-size = 15") && plan.configLines.contains("cursor-style = bar")
            && !plan.configLines.contains { $0.hasPrefix("macos-titlebar-style") }, "\(plan.configLines)")
    r.check("app: settings.json wins over cmux.json and defaults (dark, quit without asking, match terminal)",
            plan.appearance == .dark && plan.warnBeforeQuit == false && plan.sidebarMatch == true)
    r.check("…window frame from lastWindowGeometry, sidebar width from the session", plan.windowFrame == NSRect(x: 40, y: 60, width: 1100, height: 700)
            && plan.sidebarWidth == 236 && plan.sidebarVisible == true)
    r.check("notifications: Glass, Dock badge, no pane ring", plan.sound == .some("Glass") && plan.dockBadge == true && plan.unreadRing == false)
    r.check("shortcuts: splitRight -> Ghostty keybind, toggleSidebar -> Bratty's own, cmux's keybind kept",
            plan.keybinds.contains("keybind = super+alt+d=new_split:right") && plan.brattyShortcuts["toggleSidebar"] == "cmd+b"
            && plan.keybinds.contains("keybind = super+k=clear_screen"), "\(plan.keybinds) \(plan.brattyShortcuts)")
    r.check("workspaces: 3, with names, the red one's color, splits and cwd", plan.workspaces.map { $0.customTitle ?? "-" } == ["auth fix", "build", "-"]
            && plan.workspaces[1].accent == CmuxImport.nearestAccent("#C0392B") && plan.workspaces[1].root.axis == .horizontal
            && plan.workspaces[1].root.children?[1].axis == .vertical && abs((plan.workspaces[1].root.ratio ?? 0) - 0.3) < 0.001
            && plan.workspaces[1].root.children?[1].children?[0].pane?.cwd == "/usr/bin")
    r.check("…the Claude pane resumes its session", plan.workspaces[0].root.pane?.claudeSession == sid
            && plan.workspaces[0].root.pane?.resumeCommand == "claude --permission-mode auto --resume \(sid)")
    let ni = plan.notImported.joined(separator: " | ")
    r.check("not imported, listed: browser, SSH, the titlebar key, browserBack, minimalMode, paneFlash, preferredEditor",
            ni.contains("Browser") && ni.contains("SSH") && ni.contains("macos-titlebar-style") && ni.contains("browserBack")
            && ni.contains("app.minimalMode") && ni.contains("paneFlash") && ni.contains("app.preferredEditor"), ni)
    let vm = CmuxImportModel(plan: plan, firstLaunch: true)
    r.check("the sheet: every section checked, workspaces ON at first launch", vm.enabledSections == Set(CmuxImportPlan.Section.allCases))
    r.check("…from the menu after an import, workspaces start OFF", CmuxImportModel(plan: plan, firstLaunch: false).enabled[.workspaces] == false)

    await checkCmuxOneClick(r, c, src, cfgURL)

    let n0 = c.model.workspaces.count
    let date = Date(timeIntervalSince1970: 1_793_600_000)
    let result = c.importFromCmux(plan, sections: Set(CmuxImportPlan.Section.allCases), date: date)
    r.check("Import: one-line result", result.hasPrefix("Brought over") && result.contains("3 workspaces"), result)
    let cfg2 = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
    r.check("…Bratty's config gets one dated block, the user's lines kept", cfg2.contains("# Imported from cmux on 2026-11-0")
            && cfg2.contains("# cmux import start") && cfg2.contains("# my note") && cfg2.contains("keybind = super+alt+d=new_split:right"), cfg2)
    r.check("…and it's live: Dracula in dark, 15pt", configFloat(c.runtime.config, "font-size") == 15, "\(configFloat(c.runtime.config, "font-size") ?? -1)")
    let splitKey = c.keyEquivalent(forGhosttyAction: "new_split:right")
    let allItems: [NSMenuItem] = (NSApp.mainMenu?.items ?? []).flatMap { $0.submenu?.items ?? [] }
    let toggle: NSMenuItem? = allItems.first { $0.title == "Toggle Sidebar" }
    let splitOK = splitKey?.0 == "d" && splitKey?.1 == [.command, .option]
    let toggleOK = toggle?.keyEquivalent == "b" && toggle?.keyEquivalentModifierMask == [.command]
    r.check("…menus take the shortcuts: ⌥⌘D Split Right, ⌘B Toggle Sidebar", splitOK && toggleOK,
            "\(String(describing: splitKey)) \(toggle?.keyEquivalent ?? "nil")")
    r.check("…app and notification settings", c.settings.appearance == .dark && !c.settings.warnBeforeQuit && c.settings.sidebarMatchesTerminal
            && c.settings.notificationSound == "Glass" && c.settings.dockBadge && !c.settings.unreadRing && c.importedWindowFrame?.width == 1100
            && c.model.sidebarWidth == 236)
    let imported = c.model.workspaces.filter { $0.id.hasPrefix("cmux-") }
    r.check("…3 workspaces opened with their names and layouts", c.model.workspaces.count == n0 + 3 && imported.map(\.title).prefix(2) == ["auth fix", "build"]
            && imported[1].panes.count == 3 && imported[1].panes.map(\.cwd) == ["/usr", "/usr/bin", "/tmp"], imported.map(\.title).joined(separator: ","))
    let claudePane = imported[0].panes[0]
    let typed = await sinks.wait(claudePane.id, contains: "claude --permission-mode auto --resume \(sid)", timeout: 5)
    r.check("…the Claude pane resumes: claude --permission-mode auto --resume <id>", claudePane.claudeSessionID == sid && typed,
            sinks.text(claudePane.id))
    let cfgBytes = sha(cfgURL)
    let again = c.importFromCmux(plan, sections: Set(CmuxImportPlan.Section.allCases), date: date)
    r.check("importing again: no duplicate workspaces, the config byte-identical", c.model.workspaces.count == n0 + 3 && sha(cfgURL) == cfgBytes
            && (try? String(contentsOf: cfgURL, encoding: .utf8))?.components(separatedBy: "# cmux import start").count == 2, again)
    r.check("cmux's files are byte-identical afterwards", files.map(sha) == before)
    r.check("…and the first-launch offer is done", !c.shouldOfferCmuxImport(src))
    await checkCmuxReal(r, c)
    await checkSSH(r, c, cfgURL)
    c.setAppearance(.system)
    return finish(r, c)
}

@MainActor
func checkColors(_ r: Report, _ c: BrattyController, _ m: SettingsModel, _ cfgURL: URL) {
    r.section = "colors"
    BrattyTokens.ChromeTheme.shared.replace(light: nil, dark: nil)  // the built-in token values
    typealias C = BrattyTokens.Colors
    func hex(_ color: () -> NSColor, dark: Bool) -> String {
        var out = ""
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { out = hexOf(color()) }
        return out
    }
    func both(_ t: BrattyTokens.DynamicColor) -> [String] { [hex({ t.nsColor }, dark: false), hex({ t.nsColor }, dark: true)] }
    func config() -> String { (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? "" }
    let settingsURL = paths.stateDir.appendingPathComponent("settings.plist")

    c.settings.colorOverrides = [:]
    r.check("[colors] no overrides: sidebarTint and textPrimary are the token values",
            both(C.sidebarTint) == ["#eceff4", "#292e39"] && both(C.textPrimary) == ["#2e3440", "#eceff4"],
            "\(both(C.sidebarTint)) \(both(C.textPrimary))")

    c.setColorOverride("sidebar", dark: false, hex: "#102030")
    r.check("[colors] a sidebar override changes sidebarTint and sidebarBackground for that appearance only",
            both(C.sidebarTint) == ["#102030", "#292e39"] && both(C.sidebarBackground) == ["#102030", "#292e39"],
            "\(both(C.sidebarTint)) \(both(C.sidebarBackground))")
    c.applySidebarLook()
    let tint = c.root.sidebarBackdrop.tint.color
    r.check("[colors] …and the backdrop's tint after applySidebarLook()", hex({ tint }, dark: false) == "#102030"
            && hex({ tint }, dark: true) == "#292e39", hex({ tint }, dark: false))
    NSApp.appearance = NSAppearance(named: .aqua)
    c.applySidebarLook()
    r.check("[colors] a dark sidebar color under light mode gives the rows light text", c.root.sidebarHost.appearance?.name == .darkAqua)
    NSApp.appearance = nil

    _ = BrattySettings(url: paths.stateDir.appendingPathComponent("none.plist"))
    let relaunched = BrattySettings(url: settingsURL)
    r.check("[colors] the override survives a new read of settings.plist", relaunched.colorOverrides["sidebar"] == ["light": "#102030"]
            && both(C.sidebarTint)[0] == "#102030")
    c.setColorOverride("sidebar", dark: false, hex: nil)
    r.check("[colors] reset restores the token value", both(C.sidebarTint) == ["#eceff4", "#292e39"]
            && c.settings.colorOverrides.isEmpty && c.root.sidebarHost.appearance == nil)

    c.setColorOverride("workspace.2", dark: true, hex: "#abcdef")
    r.check("[colors] a workspace accent override changes workspaceAccents[2] only",
            both(C.workspaceAccents[2]) == ["#8e5f87", "#abcdef"] && both(C.workspaceAccents[1])[1] == "#d08770")

    m.setAppColor(C.textPrimary, dark: false, NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    m.chooseTheme(m.galleryDark ? m.darkTheme : m.lightTheme)
    r.check("[colors] the picker sets a color, and choosing a theme keeps it", m.isOverridden("textPrimary", dark: false)
            && both(C.textPrimary)[0] == "#ff0000")

    BrattyTokens.ChromeTheme.shared.replace(light: nil, dark: nil)
    try? Data().write(to: settingsURL.appendingPathExtension("bad"))
    let broken: [String: Any] = ["colorOverrides": ["sidebar": ["light": "#zzz", "dark": 7], "accent": "no", "textPrimary": ["light": "#00ff00"]]]
    let badURL = settingsURL.appendingPathExtension("bad")
    try? PropertyListSerialization.data(fromPropertyList: broken, format: .xml, options: 0).write(to: badURL)
    let bad = BrattySettings(url: badURL)
    r.check("[colors] malformed hex strings in the plist are ignored", bad.colorOverrides == ["textPrimary": ["light": "#00ff00"]]
            && both(C.sidebarTint) == ["#eceff4", "#292e39"], "\(bad.colorOverrides)")

    c.setTerminalColor("background", hex: "#123456")
    r.check("[colors] a terminal background override lands in the config file and is live", config().contains("background = #123456")
            && c.runtime.background.map(hexOf) == "#123456", config())
    c.setTerminalColor("palette.1", hex: "#aa0000")
    c.setTerminalColor("palette.2", hex: "#00aa00")
    c.setTerminalColor("palette.1", hex: nil)
    r.check("[colors] ANSI entries are set and reset one by one", !config().contains("palette = 1=") && config().contains("palette = 2=#00aa00"), config())
    c.setTerminalColor("background", hex: nil)
    r.check("[colors] …and reset removes it", !config().contains("background = #123456"), config())
    m.resetAllColors()
    BrattyTokens.ChromeTheme.shared.replace(light: nil, dark: nil)
    r.check("[colors] Reset All Colors resets app colors and keeps the config file's terminal colors", c.settings.colorOverrides.isEmpty
            && config().contains("palette = 2=#00aa00") && both(C.textPrimary) == ["#2e3440", "#eceff4"], config())
    c.setTerminalColor("palette.2", hex: nil)
}

/// Remote hosts rarely know `xterm-ghostty`, and the sidebar's 1 s tick must be nearly free.
@MainActor
func checkSSH(_ r: Report, _ c: BrattyController, _ cfgURL: URL) async {
    r.section = "ssh"
    func paneTerm() async -> String {
        let pane = c.newWorkspace().panes[0]
        _ = await sinks.waitReady(pane.id)
        let env = (try? String(contentsOf: sinks.dir.appendingPathComponent("\(pane.id).env"), encoding: .utf8)) ?? ""
        return env.split(separator: "\n").first { $0.hasPrefix("TERM=") }.map { String($0.dropFirst(5)) } ?? "-"
    }
    let before = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
    let term = await paneTerm()
    r.check("[ssh] a pane's TERM is one remote hosts know (xterm-256color)", term == "xterm-256color", term)
    try? (before + "\nterm = xterm-ghostty\n").write(to: cfgURL, atomically: true, encoding: .utf8)
    _ = c.runtime.reloadConfig()
    let own = await paneTerm()
    r.check("[ssh] a user's own term setting wins", own == "xterm-ghostty", own)
    try? before.write(to: cfgURL, atomically: true, encoding: .utf8)
    _ = c.runtime.reloadConfig()

    while c.model.workspaces.count < 4 { _ = await paneTerm() }
    await sleepMs(1500)  // the panes' output settles
    c.refreshRows()
    var reads = c.rowReads
    c.refreshRows()
    r.check("[ssh] a tick with unchanged panes reads no screen", c.rowReads == reads, "\(c.rowReads - reads) reads")
    let clock = ContinuousClock()
    var costs: [Double] = []
    reads = c.rowReads
    for _ in 0..<20 {
        let d = clock.measure { c.refreshRows() }
        costs.append(Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000)
    }
    let median = costs.sorted()[costs.count / 2]
    let n = c.model.workspaces.count
    print("INFO  [ssh] tick with \(n) workspaces: median \(String(format: "%.3f", median)) ms, \(c.rowReads - reads) screen reads in 20 ticks")
    r.check("[ssh] one tick with 4+ idle workspaces costs under 2 ms", median < 2, "\(median) ms, \(n) workspaces")
}

/// Every section renders at the minimum and default sizes, each setting's row is there exactly
/// once, and no row reaches past the detail column.
@MainActor
func checkSettingsSections(_ r: Report, _ m: SettingsModel) async {
    r.section = "settings sections"
    let expected: [SettingsTab: Set<String>] = [
        .appearance: ["appearance", "sidebarMatchesTerminal", "theme", "appIcon"],
        .colors: ["colorOverrides", "terminalColors"],
        .font: ["font-family", "font-size"],
        .panes: ["tabBarWithOneTab", "drawRate", "restoreScrollback", "warnBeforeQuit", "contextWarnAt", "tmuxVisibility"],
        .notifications: ["notificationSound", "dockBadge", "unreadRing", "remindAfterMinutes", "remindNotification"],
        .ssh: ["sshConnectionSharing", "sshFollowNewTabs", "remoteFilesAutoOpen", "reportAsGhostty"],
        .agents: ["claudeHooks", "codexHooks", "claudeSkill", "sharedSkill", "piExtension", "removeAction",
                 "allowCrossPaneSend", "agentInventory"],
        .browser: ["openLinksIn", "sshLinksInBrowser", "externalSites", "sshBrowserProxy", "webExtensions"],
        .privacy: ["hideSecrets", "secretsKeep", "allowExternalSend"],
        .importConfig: ["cmux", "configFile"],
    ]
    let all = expected.values.flatMap { $0 }
    r.check("no setting is listed in two sections (\(all.count) rows)", Set(all).count == all.count && expected.count == SettingsTab.allCases.count)
    let s = m.controller!.settings
    r.check("new settings start at their defaults", s.openLinksIn == "system" && s.externalSites.isEmpty
            && s.tmuxVisibility && s.sshBrowserProxy && s.sshLinksInBrowser)
    m.setSSHLinksInBrowser(false)
    r.check("the ssh links switch is saved and reaches link routing",
            !s.sshLinksInBrowser && !SSHBrowser.shared.preferences().sshLinks)
    m.setSSHLinksInBrowser(true)
    r.check("and back on", s.sshLinksInBrowser && SSHBrowser.shared.preferences().sshLinks)
    let codex = m.codexFound
    m.codexFound = true
    for size in [SettingsRootView.minimumSize, SettingsRootView.defaultSize] {
        let width = size.width - SettingsRootView.sidebarWidth
        for tab in SettingsTab.allCases {
            let probe = SettingsRowProbe()
            // Tall, so rows below the fold are laid out too.
            let v = NSHostingView(rootView: SettingsDetailView(tab: tab, model: m).environment(\.settingsRowProbe, probe))
            v.sizingOptions = []
            let holder = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: width, height: 3000),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            holder.isReleasedWhenClosed = false
            holder.contentView = v
            v.frame = NSRect(x: 0, y: 0, width: width, height: 3000)
            v.layoutSubtreeIfNeeded()
            await sleepMs(200)
            v.layoutSubtreeIfNeeded()
            let found = Set(probe.rows.keys)
            // The app icon section marks its header, grid and footer (AppIcon.swift).
            let twice = probe.rows.filter { $0.key != "appIcon" && $0.value.count != 1 }.map(\.key)
            let wide = probe.rows.filter { $0.value.values.contains { $0.minX < -0.5 || $0.maxX > width + 0.5 } }.map(\.key)
            r.check("\(tab.title) at \(Int(size.width)): every row once, inside the column",
                    found == expected[tab] && twice.isEmpty && wide.isEmpty,
                    "found \(found.sorted()) twice \(twice) wide \(wide)")
            holder.contentView = nil
            await checkSettingsReach(r, m, tab, size)
        }
    }
    m.codexFound = codex
}

/// The detail column at its real height: scrolled to the end, no row is left below the fold.
@MainActor
func checkSettingsReach(_ r: Report, _ m: SettingsModel, _ tab: SettingsTab, _ size: NSSize) async {
    func scrollViews(_ view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
    }
    let width = size.width - SettingsRootView.sidebarWidth
    let probe = SettingsRowProbe()
    let v = NSHostingView(rootView: SettingsDetailView(tab: tab, model: m).environment(\.settingsRowProbe, probe))
    v.sizingOptions = []
    let holder = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: width, height: size.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    holder.isReleasedWhenClosed = false
    holder.contentView = v
    func settle() async {
        v.layoutSubtreeIfNeeded()
        await sleepMs(200)
        v.layoutSubtreeIfNeeded()
    }
    await settle()
    // Twice: lazy rows built by the first scroll can make the document taller.
    for _ in 0..<2 {
        if let outer = scrollViews(v).first, let doc = outer.documentView {
            doc.scroll(NSPoint(x: 0, y: doc.isFlipped ? doc.bounds.height : 0))
        }
        await settle()
    }
    let below = probe.rows.filter { $0.value.values.contains { $0.maxY > size.height + 0.5 } }.map(\.key)
    r.check("\(tab.title) at \(Int(size.width))x\(Int(size.height)): every row reachable by scrolling",
            !probe.rows.isEmpty && below.isEmpty, "below the fold \(below.sorted())")
    holder.contentView = nil
}

/// `--settings-shots D`: each Settings tab and the cmux import sheet, light and dark, offscreen.
@MainActor
func runGalleryShots(_ dir: URL) async -> Int32 {
    setenv("BRATTY_IGNORE_GHOSTTY_CONFIG", "1", 1)
    let c = makeController()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    c.openSettings()
    guard let m = c.settingsModel else { return 1 }
    m.darkTheme = "Bratty Graphite"
    let shots: [(String, Bool, ThemeFilter, String)] = [("dark", true, .all, ""), ("light", false, .all, ""), ("warm", true, .warm, ""),
                                                        ("neutral", true, .neutral, ""), ("blue", true, .blue, ""), ("search", true, .all, "fox")]
    for (name, dark, filter, query) in shots {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        m.galleryDark = dark
        let v = NSHostingView(rootView: Form { ThemeSection(model: m, query: query, filter: filter) }.formStyle(.grouped).frame(width: 700)
            .fixedSize(horizontal: false, vertical: true))
        let holder = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 700, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
        holder.appearance = NSApp.appearance
        holder.contentView = v
        v.layoutSubtreeIfNeeded()
        holder.setContentSize(v.fittingSize)
        v.layoutSubtreeIfNeeded()
        await sleepMs(500)
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return 1 }
        v.cacheDisplay(in: v.bounds, to: rep)
        let url = dir.appendingPathComponent("gallery-\(name).png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("wrote \(url.path)")
    }
    return 0
}

@MainActor
func runSettingsShots(_ dir: URL) async -> Int32 {
    let c = makeController()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try? BrattyConfigFile().set("font-family", ["\"\"", "D2Coding", "Pravka Nerd Font Mono"])
    c.openSettings()
    guard let m = c.settingsModel else { return 1 }
    func render<V: View>(_ view: V, _ name: String, dark: Bool) async {
        let v = NSHostingView(rootView: view)
        let holder = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 900, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
        holder.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        holder.contentView = v
        v.layoutSubtreeIfNeeded()
        holder.setContentSize(v.fittingSize)
        v.layoutSubtreeIfNeeded()
        await sleepMs(500)
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        let url = dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("wrote \(url.path)")
    }
    for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        m.galleryDark = dark
        for tab in SettingsTab.allCases {
            await render(SettingsShotFrame(tab: tab, model: m), "settings-\(tab.title.lowercased())", dark: dark)
        }
    }
    // #7: a theme given as a long file path (cmux import) must not push the window wider.
    NSApp.appearance = NSAppearance(named: .aqua)
    let (light0, dark0) = (m.lightTheme, m.darkTheme)
    m.lightTheme = "/Users/someone/.config/ghostty/themes/Concoctis-Dark-Soft"
    m.darkTheme = "/Users/someone/.config/ghostty/themes/A-Very-Long-Theme-Name-From-Somewhere"
    m.galleryDark = false
    await render(SettingsShotFrame(tab: .appearance, model: m), "settings-appearance-theme-path", dark: false)
    (m.lightTheme, m.darkTheme) = (light0, dark0)
    let home = paths.stateDir.appendingPathComponent("cmux-home", isDirectory: true)
    _ = writeCmuxFixture(home)
    let vm = CmuxImportModel(plan: CmuxImport.plan(CmuxSources(home: home)), firstLaunch: true)
    for dark in [false, true] {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        await render(CmuxImportView(model: vm), "cmux-import", dark: dark)
    }
    vm.choosing = true
    await render(CmuxImportView(model: vm), "cmux-import-choose", dark: false)
    vm.result = "Brought over theme and fonts, app settings, notifications, shortcuts and 3 workspaces."
    vm.canUndo = true
    await render(CmuxImportView(model: vm), "cmux-import-done", dark: false)
    NSApp.appearance = nil
    c.shutdown()
    return 0
}

/// A section as the window shows it: the list (drawn here) beside the section's view.
struct SettingsShotFrame: View {
    let tab: SettingsTab
    let model: SettingsModel
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(SettingsTab.allCases, id: \.self) { t in
                    Label(t.title, systemImage: t.symbol)
                        .foregroundStyle(t == tab ? BrattyTokens.Colors.accent.color : BrattyTokens.Colors.textPrimary.color)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                }
                Spacer()
            }
            .padding(.top, 12)
            .frame(width: SettingsRootView.sidebarWidth, alignment: .leading)
            Divider()
            SettingsDetailView(tab: tab, model: model)
        }
        .frame(width: SettingsRootView.defaultSize.width, height: SettingsRootView.defaultSize.height)
        .background(BrattyTokens.Colors.sidebarBackground.color)
    }
}

/// The sheet as the user meets it: one button (Return) brings everything over, Undo Import puts
/// Bratty back (config bytes, settings, the workspaces it opened unless changed), "Choose what to
/// import…" narrows it down.
@MainActor
func checkCmuxOneClick(_ r: Report, _ c: BrattyController, _ src: CmuxSources, _ cfgURL: URL) async {
    func menuTitles() -> [String] { (NSApp.mainMenu?.items ?? []).flatMap { $0.submenu?.items ?? [] }.map(\.title) }
    // A first launch: only the empty shell Bratty opened.
    c.closeWorkspaces(c.model.workspaces)
    let fresh = c.model.workspaces.first
    let cfg0 = sha(cfgURL), n0 = c.model.workspaces.count, sel0 = c.model.selectedID
    r.check("first launch: one untouched shell", n0 == 1 && fresh.map(c.isUntouchedFirst) == true)
    let appearance0 = c.settings.appearance, sound0 = c.settings.notificationSound, width0 = c.model.sidebarWidth
    c.presentCmuxImport(firstLaunch: true, from: src)
    guard let vm = c.cmuxImportModel else { r.check("the sheet's model exists", false); return }
    r.check("one click: everything Bratty supports is on, the checkboxes folded away", vm.enabledSections == Set(CmuxImportPlan.Section.allCases) && !vm.choosing)
    r.check("…its one-line summary", vm.plan.headline.hasPrefix("Theme, font") && vm.plan.headline.hasSuffix("and 3 open workspaces")
            && vm.plan.headline.contains(" shortcuts"), vm.plan.headline)
    r.check("…no Undo before importing", !menuTitles().contains("Undo cmux Import") && !vm.canUndo)
    vm.onImport?()  // the primary button (Return)
    r.check("…the untouched first shell gives way: cmux's workspaces start at the top", c.model.workspaces.count == 3
            && c.model.workspaces.allSatisfy { $0.id.hasPrefix("cmux-") }, c.model.workspaces.map(\.id).joined(separator: ","))
    r.check("…Return: config, settings and 3 workspaces come over", (vm.result ?? "").hasPrefix("Brought over")
            && sha(cfgURL) != cfg0 && c.settings.appearance == .dark && c.settings.notificationSound == "Glass", vm.result ?? "-")
    r.check("…the confirmation: Undo Import, one line of what Bratty doesn't have, a menu item",
            vm.canUndo && (vm.plan.notImportedLine ?? "").contains("more") && menuTitles().contains("Undo cmux Import"))
    let imported = c.model.workspaces.filter { $0.id.hasPrefix("cmux-") }
    if let mine = imported.last { c.renameWorkspace(mine, to: "mine now") }
    imported.first?.panes.first?.surface.pasteText("make test")  // used: typed in, nothing else changed
    let usedIDs = [imported.first?.id, imported.last?.id]
    vm.onUndo?()
    r.check("Undo: Bratty's config back to its exact bytes, settings and sidebar back", sha(cfgURL) == cfg0 && c.settings.appearance == appearance0
            && c.settings.notificationSound == sound0 && c.model.sidebarWidth == width0 && c.settings.cmuxImportedAt == nil)
    r.check("…the first shell is back on top (same id), the untouched import closes, the renamed and the typed-in ones stay (and it says so)",
            c.model.workspaces.count == 3 && c.model.workspaces.first?.id == fresh?.id
            && usedIDs.allSatisfy { id in c.model.workspaces.contains { $0.id == id } }
            && (vm.result ?? "").contains("Kept 2 workspaces you used.") && c.model.selectedID == sel0, vm.result ?? "-")
    r.check("…Undo is gone (sheet and menu)", !vm.canUndo && !menuTitles().contains("Undo cmux Import") && c.undoCmuxImport() == "Nothing to undo.")
    c.model.workspaces.filter { $0.id.hasPrefix("cmux-") }.forEach { c.closeWorkspace($0) }
    c.model.workspaces.first?.panes.first?.surface.pasteText("ls")
    c.importFromCmux(CmuxImport.plan(src), sections: [.workspaces])
    r.check("a first shell the user typed in stays, the imports go below it", c.model.workspaces.count == 4 && c.model.workspaces.first?.id == fresh?.id)
    c.undoCmuxImport()
    r.check("…undo: just that shell again", c.model.workspaces.count == 1 && c.model.workspaces.first?.id == fresh?.id)

    // A workspace whose agent session changed since the import (a new claude in it) is in use: it stays.
    c.importFromCmux(CmuxImport.plan(src), sections: [.workspaces])
    let again = c.model.workspaces.filter { $0.id.hasPrefix("cmux-") }
    again.first?.panes.first?.claudeSessionID = UUID().uuidString.lowercased()
    let undone = c.undoCmuxImport()
    r.check("…a workspace with another agent session since the import stays open, the rest close",
            c.model.workspaces.count == 2 && c.model.workspaces.contains { $0.id == again.first?.id }
            && undone.contains("Kept 1 workspace you used."), undone)
    c.model.workspaces.filter { $0.id.hasPrefix("cmux-") }.forEach { c.closeWorkspace($0) }

    // Undo reverts only what the import touched: a setting, a config line and the sidebar changed
    // after it stay; the import's own block, settings and sidebar width go back.
    let cfgText0 = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
    c.importFromCmux(CmuxImport.plan(src), sections: [.look, .app, .notifications])
    let blockIn = BrattyConfigFile().block(BrattyController.cmuxBlock) != nil
    c.settings.notificationSound = "Ping"   // changed after the import
    try? BrattyConfigFile().set("scrollback-limit", ["12345"])
    c.model.sidebarWidth = 333
    c.undoCmuxImport()
    let cfgText1 = (try? String(contentsOf: cfgURL, encoding: .utf8)) ?? ""
    r.check("Undo after later changes: the setting changed since stays, the import's own settings go back",
            c.settings.notificationSound == "Ping" && c.settings.appearance == appearance0,
            "sound \(c.settings.notificationSound ?? "nil") appearance \(c.settings.appearance)")
    r.check("…the import's config block goes, the line added since stays", blockIn && BrattyConfigFile().block(BrattyController.cmuxBlock) == nil
            && cfgText1.contains("scrollback-limit = 12345")
            && cfgText1.replacingOccurrences(of: "scrollback-limit = 12345\n", with: "") == cfgText0,
            cfgText1.split(separator: "\n").joined(separator: " | "))
    r.check("…the sidebar width set since stays", c.model.sidebarWidth == 333)
    try? BrattyConfigFile().set("scrollback-limit", [])
    c.settings.notificationSound = sound0
    c.model.sidebarWidth = width0

    c.presentCmuxImport(from: src)
    guard let vm2 = c.cmuxImportModel, vm2 !== vm else { r.check("the menu opens the same sheet", false); return }
    vm2.choosing = true
    vm2.enabled[.look] = false
    vm2.enabled[.shortcuts] = false
    vm2.enabled[.workspaces] = false
    vm2.onImport?()
    r.check("Choose what to import…: unchecked sections stay out (config untouched, no workspaces)",
            sha(cfgURL) == cfg0 && c.model.workspaces.count == n0 && c.settings.appearance == .dark, vm2.result ?? "-")
    vm2.onUndo?()
    r.check("…and undo that too", c.settings.appearance == appearance0 && c.cmuxUndo == nil)

    // cmux still running: its panes hold the sessions, so the import opens plain shells there.
    let realCheck = CmuxImport.cmuxRunning
    CmuxImport.cmuxRunning = { true }
    c.presentCmuxImport(firstLaunch: true, from: src)
    guard let vm3 = c.cmuxImportModel else { r.check("the sheet's model exists", false); return }
    r.check("cmux running: the sheet says to quit it first (or import without sessions)", vm3.cmuxRunning && vm3.enabled[.workspaces] == true)
    vm3.onImport?()
    let shells = c.model.workspaces.filter { $0.id.hasPrefix("cmux-") }.flatMap(\.panes)
    r.check("…import opens shells in those directories, no session resumed (nothing typed)",
            !shells.isEmpty && shells.allSatisfy { $0.claudeSessionID == nil && $0.resumeCommand == nil && $0.cwd != nil }
            && (vm3.result ?? "").contains("cmux is running"), vm3.result ?? "-")
    for p in shells { _ = await sinks.waitReady(p.id) }
    await sleepMs(300)
    let typed = String(decoding: shells.flatMap { sinks.bytes($0.id) }, as: UTF8.self)
    r.check("…no resume command reached any pane", !typed.contains("--resume"), typed)
    vm3.onUndo?()
    CmuxImport.cmuxRunning = { false }
    c.presentCmuxImport(firstLaunch: true, from: src)
    r.check("cmux not running: no warning", c.cmuxImportModel?.cmuxRunning == false)
    CmuxImport.cmuxRunning = realCheck
}
