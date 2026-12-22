import AppKit
import BrattyHooks
import BrattyTerminal
import BrattyTokens
import Observation
import SwiftUI

private typealias T = BrattyTokens

// Settings (⌘,): a resizable window with a section list, System Settings style
// (the views are in SettingsSections.swift). Terminal ones (theme, font, size) write `~/.config/bratty/config`
// (Ghostty syntax, other lines kept) and reload every pane at once; the rest are Bratty's own
// settings. Headless, the window is built but never shown.

/// A theme's colors, read from its Ghostty theme file (for the gallery's previews).
public struct ThemePalette: Equatable {
    public var background: NSColor
    public var foreground: NSColor
    public var ansi: [Int: NSColor]

    static var themeDirs: [URL] {
        var d: [URL] = []
        if let r = ProcessInfo.processInfo.environment["GHOSTTY_RESOURCES_DIR"] { d.append(URL(fileURLWithPath: r).appendingPathComponent("themes")) }
        if let r = Bundle.main.resourceURL { d.append(r.appendingPathComponent("ghostty/themes")) }
        return d
    }

    public static func load(_ name: String) -> ThemePalette? {
        guard let text = themeDirs.lazy.compactMap({ try? String(contentsOf: $0.appendingPathComponent(name), encoding: .utf8) }).first
        else { return nil }
        var bg: NSColor?, fg: NSColor?, ansi: [Int: NSColor] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let parts = raw.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "background": bg = color(parts[1])
            case "foreground": fg = color(parts[1])
            case "palette":
                let kv = parts[1].split(separator: "=", maxSplits: 1)
                if kv.count == 2, let i = Int(kv[0]), let c = color(String(kv[1])) { ansi[i] = c }
            default: break
            }
        }
        guard let bg, let fg else { return nil }
        return ThemePalette(background: bg, foreground: fg, ansi: ansi)
    }

    static func color(_ hex: String) -> NSColor? {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

/// What the Settings window shows; every change goes straight to the controller.
@MainActor @Observable
public final class SettingsModel {
    @ObservationIgnored weak var controller: BrattyController?
    /// The section the window shows.
    var tab = SettingsTab.appearance
    public var appearance: BrattySettings.Appearance = .system
    public var appIcon = AppIcons.defaultID
    public var lightTheme = "Nord Light"

    /// A theme can be a file path (`theme = /Users/me/.config/ghostty/themes/X`, common after a cmux import).
    /// Show only the file name, capped, so a long path can't push the Settings window wider (#7).
    public static func themeLabel(_ theme: String) -> String {
        let name = theme.contains("/") ? (theme as NSString).lastPathComponent : theme
        return name.count > 24 ? String(name.prefix(23)) + "…" : name
    }
    public var darkTheme = "Nord"
    /// The gallery shows the light or the dark themes.
    public var galleryDark = true
    public var sidebarMatch = false
    /// The terminal colors Bratty's config overrides (key or `palette.N`).
    var terminalColors: [String: NSColor] = [:]
    /// Terminal writes waiting for a color drag to pause (each one reloads every pane).
    @ObservationIgnored private var pendingColors: [String: Task<Void, Never>] = [:]
    public var tabBarWithOneTab = true
    public var fontFamily = BrattyConfig.defaultFontFamily
    public var fallbacks: [String] = []
    public var fontSize: Double = 13
    public var fontQuery = ""
    public var sound = "Off"
    public var dockBadge = false
    public var unreadRing = true
    public var remindAfter = 3
    public var remindNotification = false
    public var warnBeforeQuit = true
    public var restoreScrollback = true
    public var sshConnectionSharing = true
    public var remoteFilesAutoOpen = true
    public var sshFollowNewTabs = true
    public var removeAction: BrattySettings.RemoveAction = .ask
    public var allowExternalSend = false
    public var allowCrossPaneSend = false
    public var drawRate = DrawRate.balanced
    public var hideSecrets = false
    public var secretsKeep = "ANTHROPIC_API_KEY"
    public var reportAsGhostty = false
    public var contextWarnAt = 0
    public var hooksInstalled = false
    /// Installed hooks miss events this release listens to.
    public var hooksNeedUpdate = false
    public var codexHooksNeedUpdate = false
    public var hooksFromLmux = false
    public var codexHooksFromLmux = false
    public var openLinksIn = "system"
    public var sshLinksInBrowser = true
    /// Comma-separated, as typed.
    public var externalSites = ""
    public var sshBrowserProxy = true
    /// Whether the current pane's ssh session is shared (Settings > Browser).
    public var sshShareStatus = "Current pane: checking."
    func refreshSSHShareStatus() async { sshShareStatus = await controller?.sshShareStatus() ?? "Current pane: not in an ssh session." }
    public var tmuxVisibility = true
    /// Codex CLI: found on this Mac, Bratty's hooks installed, and whether Codex trusted them.
    public var codexFound = false
    public var codexHooksInstalled = false
    public var codexTrust: CodexHookInstaller.Trust = .notInstalled
    public var cmuxFound = false
    @ObservationIgnored lazy var families: [String] = BrattyFonts.families()
    @ObservationIgnored var palettes: [String: ThemePalette] = [:]

    static let sounds = ["Off", "Default", "Glass", "Ping", "Pop", "Purr", "Tink", "Submarine", "Hero", "Funk"]

    init(controller: BrattyController) { self.controller = controller; reload() }

    /// Re-read everything (the window opens, the config changed elsewhere).
    func reload() {
        guard let c = controller else { return }
        appearance = c.settings.appearance
        appIcon = c.settings.appIcon
        let t = BrattyThemes.parse(BrattyThemes.current)
        lightTheme = t.light
        darkTheme = t.dark
        galleryDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        sidebarMatch = c.settings.sidebarMatchesTerminal
        terminalColors = TerminalColors.current()
        tabBarWithOneTab = c.settings.tabBarWithOneTab
        let chain = BrattyConfig.fontFamilyChain()
        fontFamily = chain.first ?? (c.runtime.fontProfile == .korean ? BrattyConfig.defaultFontFamily : BrattyFonts.embedded)
        fallbacks = Array(chain.dropFirst())
        fontSize = c.fontSize
        sound = c.settings.notificationSound.map { $0 == "default" ? "Default" : $0 } ?? "Off"
        dockBadge = c.settings.dockBadge
        unreadRing = c.settings.unreadRing
        remindAfter = c.settings.remindAfterMinutes
        remindNotification = c.settings.remindNotification
        warnBeforeQuit = c.settings.warnBeforeQuit
        restoreScrollback = c.settings.restoreScrollback
        sshConnectionSharing = c.settings.sshConnectionSharing
        remoteFilesAutoOpen = c.settings.remoteFilesAutoOpen
        sshFollowNewTabs = c.settings.sshFollowNewTabs
        removeAction = c.settings.removeAction
        allowExternalSend = c.defaults.bool(forKey: "allowExternalSend")
        allowCrossPaneSend = c.defaults.bool(forKey: "allowCrossPaneSend")
        drawRate = c.settings.drawRate
        hideSecrets = c.settings.hideSecrets
        secretsKeep = c.settings.secretsKeep
        reportAsGhostty = c.settings.reportAsGhostty
        contextWarnAt = c.settings.contextWarnAt
        openLinksIn = c.settings.openLinksIn
        sshLinksInBrowser = c.settings.sshLinksInBrowser
        externalSites = c.settings.externalSites.joined(separator: ", ")
        sshBrowserProxy = c.settings.sshBrowserProxy
        tmuxVisibility = c.settings.tmuxVisibility
        refreshHooks()
        cmuxFound = CmuxSources.current.exists
    }

    /// Hooks status for both agents (after an install / uninstall, and when the window opens).
    func refreshHooks() {
        hooksInstalled = HooksSetup.isInstalled(settingsPath: HooksSetup.settingsPath())
        codexHooksInstalled = CodexHooksSetup.isInstalled()
        codexFound = codexHooksInstalled || CodexHookInstaller.isInstalled()
        codexTrust = codexHooksInstalled ? CodexHooksSetup.trust() : .notInstalled
        let hook = controller?.paths.hookBinary
        hooksFromLmux = HooksSetup.installedByLmux(settingsPath: HooksSetup.settingsPath())
        codexHooksFromLmux = HooksSetup.installedByLmux(settingsPath: CodexHooksSetup.hooksPath())
        hooksNeedUpdate = hook.map {
            HooksSetup.installedHookNeedsUpdate(settingsPath: HooksSetup.settingsPath(), hookBinary: $0)
        } ?? false
        codexHooksNeedUpdate = hook.map {
            CodexHooksSetup.installedHookNeedsUpdate(hooksPath: CodexHooksSetup.hooksPath(), hookBinary: $0)
        } ?? false
    }

    func palette(_ name: String) -> ThemePalette? {
        if let p = palettes[name] { return p }
        let p = ThemePalette.load(name)
        palettes[name] = p
        return p
    }

    // MARK: Changes

    func setAppearance(_ a: BrattySettings.Appearance) {
        appearance = a
        controller?.setAppearance(a)
        if a != .system { galleryDark = a == .dark }
    }

    func chooseAppIcon(_ id: String) {
        appIcon = id
        controller?.setAppIcon(id)
    }

    func chooseTheme(_ name: String) {
        if galleryDark { darkTheme = name } else { lightTheme = name }
        controller?.applyTheme(BrattyThemes.spec(light: lightTheme, dark: darkTheme))
    }

    func setSidebarMatch(_ on: Bool) { sidebarMatch = on; controller?.setSidebarMatchesTerminal(on) }
    func setTabBarWithOneTab(_ on: Bool) { tabBarWithOneTab = on; controller?.setTabBarWithOneTab(on) }

    func chooseFont(_ family: String) {
        fontFamily = family
        fallbacks.removeAll { $0 == family }
        controller?.applyFontChain([family] + fallbacks)
    }

    func addFallback(_ family: String) {
        guard family != fontFamily, !fallbacks.contains(family) else { return }
        fallbacks.append(family)
        controller?.applyFontChain([fontFamily] + fallbacks)
    }

    func removeFallback(_ family: String) {
        fallbacks.removeAll { $0 == family }
        controller?.applyFontChain([fontFamily] + fallbacks)
    }

    func setFontSize(_ size: Double) {
        let s = min(max(size.rounded(), 8), 32)
        guard s != fontSize else { return }
        fontSize = s
        controller?.setFontSize(s)
    }

    func setSound(_ s: String) {
        sound = s
        controller?.setNotificationSound(s == "Off" ? nil : s == "Default" ? "default" : s)
        if s != "Off", s != "Default", controller?.headless == false { NSSound(named: NSSound.Name(s))?.play() }
    }

    func setDockBadge(_ on: Bool) { dockBadge = on; controller?.settings.dockBadge = on; controller?.updateDockBadge() }
    func setUnreadRing(_ on: Bool) { unreadRing = on; controller?.settings.unreadRing = on; controller?.refreshPaneChrome() }
    func setRemindAfter(_ m: Int) { remindAfter = m; controller?.settings.remindAfterMinutes = m; controller?.updateAttention() }
    func setRemindNotification(_ on: Bool) { remindNotification = on; controller?.settings.remindNotification = on }
    func setWarnBeforeQuit(_ on: Bool) { warnBeforeQuit = on; controller?.settings.warnBeforeQuit = on }
    func setRestoreScrollback(_ on: Bool) { restoreScrollback = on; controller?.settings.restoreScrollback = on }
    func setSSHConnectionSharing(_ on: Bool) { sshConnectionSharing = on; controller?.settings.sshConnectionSharing = on }
    func setRemoteFilesAutoOpen(_ on: Bool) { remoteFilesAutoOpen = on; controller?.settings.remoteFilesAutoOpen = on; controller?.syncRemoteFiles() }
    func setSSHFollowNewTabs(_ on: Bool) { sshFollowNewTabs = on; controller?.settings.sshFollowNewTabs = on }
    func setRemoveAction(_ a: BrattySettings.RemoveAction) { removeAction = a; controller?.settings.removeAction = a }
    func setAllowExternalSend(_ on: Bool) { allowExternalSend = on; controller?.defaults.set(on, forKey: "allowExternalSend") }
    func setAllowCrossPaneSend(_ on: Bool) { allowCrossPaneSend = on; controller?.defaults.set(on, forKey: "allowCrossPaneSend") }
    func setDrawRate(_ r: DrawRate) { drawRate = r; controller?.setDrawRate(r) }
    func setHideSecrets(_ on: Bool) { hideSecrets = on; controller?.settings.hideSecrets = on }
    func setSecretsKeep(_ s: String) { secretsKeep = s; controller?.settings.secretsKeep = s }
    func setReportAsGhostty(_ on: Bool) { reportAsGhostty = on; controller?.setReportAsGhostty(on) }
    func setContextWarnAt(_ n: Int) { contextWarnAt = n; controller?.setContextWarnAt(n) }

    func setOpenLinksIn(_ v: String) { openLinksIn = v; controller?.settings.openLinksIn = v }
    func setSSHLinksInBrowser(_ on: Bool) { sshLinksInBrowser = on; controller?.settings.sshLinksInBrowser = on }
    func setExternalSites(_ text: String) {
        externalSites = text
        controller?.settings.externalSites = text.split { $0 == "," || $0.isWhitespace }.map(String.init)
    }
    func setSSHBrowserProxy(_ on: Bool) {
        sshBrowserProxy = on
        controller?.settings.sshBrowserProxy = on
        SSHBrowser.shared.proxySettingChanged()
    }
    func setTmuxVisibility(_ on: Bool) { tmuxVisibility = on; controller?.settings.tmuxVisibility = on; controller?.syncTmux() }

    static func hexString(_ c: NSColor) -> String {
        let s = c.usingColorSpace(.sRGB) ?? .black
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(s.redComponent), byte(s.greenComponent), byte(s.blueComponent))
    }

    func appColor(_ token: BrattyTokens.DynamicColor, dark: Bool) -> NSColor {
        _ = T.ColorOverrides.shared.revision
        return TerminalColors.color(token.resolved(dark: dark).hex)
    }

    func isOverridden(_ key: String, dark: Bool) -> Bool {
        _ = T.ColorOverrides.shared.revision
        let o = T.ColorOverrides.shared[key]
        return (dark ? o?.dark : o?.light) != nil
    }

    func setAppColor(_ token: BrattyTokens.DynamicColor, dark: Bool, _ color: NSColor) {
        // The picker also reports the color it was handed: that is not an override.
        let hex = Self.hexString(color)
        guard let key = token.key, hex != Self.hexString(appColor(token, dark: dark)) else { return }
        controller?.setColorOverride(key, dark: dark, hex: hex)
    }

    func resetAppColor(_ key: String, dark: Bool) { controller?.setColorOverride(key, dark: dark, hex: nil) }

    /// What the theme shows for a terminal key that isn't overridden (the shown gallery side).
    func themeColor(_ key: String) -> NSColor {
        let p = palette(galleryDark ? darkTheme : lightTheme)
        let bg = p?.background ?? .textBackgroundColor, fg = p?.foreground ?? .textColor
        switch key {
        case "background", "selection-foreground": return bg
        case "foreground", "cursor-color", "selection-background": return fg
        default: return Int(key.dropFirst(8)).flatMap { p?.ansi[$0] } ?? .gray
        }
    }

    func setTerminalColor(_ key: String, _ color: NSColor) {
        let hex = Self.hexString(color)
        guard hex != Self.hexString(terminalColors[key] ?? themeColor(key)) else { return }
        terminalColors[key] = ThemePalette.color(hex)
        pendingColors[key]?.cancel()
        pendingColors[key] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.controller?.setTerminalColor(key, hex: hex)
        }
    }

    func resetTerminalColor(_ key: String) {
        pendingColors[key]?.cancel()
        terminalColors[key] = nil
        controller?.setTerminalColor(key, hex: nil)
    }

    func resetAllColors() {
        controller?.resetAllColors()
    }

    var filteredFamilies: [String] {
        let q = fontQuery.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? families : families.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    /// The preview's font: the primary face with the fallbacks as its cascade (as the terminal draws).
    func previewFont(size: CGFloat) -> NSFont {
        let fallbackDescriptors = fallbacks.map { NSFontDescriptor(fontAttributes: [.family: $0]) }
        let d = NSFontDescriptor(fontAttributes: [.family: fontFamily == BrattyFonts.embedded ? "Menlo" : fontFamily])
            .addingAttributes([.cascadeList: fallbackDescriptors])
        return NSFont(descriptor: d, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

extension BrattyController {
    /// ⌘, (also Ghostty's `open_config`): the Settings window.
    @objc public func openSettings() {
        let w = settingsWindow ?? makeSettingsWindow()
        settingsWindow = w
        settingsModel?.reload()
        guard !headless else { return }
        w.center()
        w.makeKeyAndOrderFront(nil)
    }

    func makeSettingsWindow() -> NSWindow {
        let m = SettingsModel(controller: self)
        settingsModel = m
        let host = NSHostingController(rootView: SettingsRootView(model: m))
        host.sizingOptions = []
        let w = NSWindow(contentViewController: host)
        w.styleMask = [.titled, .closable, .resizable]
        w.title = "Settings"
        w.isReleasedWhenClosed = false
        w.setContentSize(SettingsRootView.defaultSize)
        w.contentMinSize = SettingsRootView.minimumSize
        // A new name: a frame saved by the old fixed-size window is not restored.
        w.setFrameAutosaveName("bratty.settings.split")
        return w
    }

    // MARK: Writes the Settings window makes

    public func applyFontChain(_ chain: [String]) {
        do { try BrattyConfigFile().set("font-family", ["\"\""] + chain) } catch { NSLog("bratty: writing the config failed: %@", "\(error)") }
        reloadTerminalConfig()
    }

    public func setFontSize(_ size: Double) {
        do { try BrattyConfigFile().set("font-size", [size == size.rounded() ? "\(Int(size))" : "\(size)"]) } catch {
            NSLog("bratty: writing the config failed: %@", "\(error)")
        }
        reloadTerminalConfig()
    }

    public func setNotificationSound(_ s: String?) {
        settings.notificationSound = s
        notifier.sound = s
    }
}
