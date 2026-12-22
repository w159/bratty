import AppKit
import BrattyTerminal
import BrattyTokens

/// Bratty's own app settings (not terminal keys, those live in `~/.config/bratty/config`), in
/// `<state dir>/settings.plist` (so headless runs with a temp state dir never touch the real ones).
@MainActor
public final class BrattySettings {
    public enum Appearance: String, CaseIterable { case system, light, dark }
    /// What × (and ⌘Z) on a Claude turn does: ask with a card, or run the remembered choice.
    public enum RemoveAction: String, CaseIterable { case ask, remove, removeAndRestoreFiles }

    let url: URL
    private var values: [String: Any]

    init(url: URL) {
        self.url = url
        let data = try? Data(contentsOf: url)
        values = data.flatMap {
            try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
        } ?? [:]
        loadColorOverrides()
        // Unreadable: kept aside (like layout.json) before the next change writes defaults over it.
        if let data, !data.isEmpty, values.isEmpty {
            let bad = url.path + ".bad-\(Int(Date().timeIntervalSince1970))"
            if FileManager.default.createFile(atPath: bad, contents: data, attributes: [.posixPermissions: 0o600]) {
                NSLog("bratty: settings.plist could not be read; kept as %@", (bad as NSString).lastPathComponent)
            }
        }
    }

    private func get(_ key: String) -> Any? { values[key] }
    private func put(_ key: String, _ value: Any?) {
        values[key] = value
        save()
    }
    private func save() {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// Every value as it is now (Undo Import).
    var snapshot: [String: Any] { values }
    /// Undo Import: put back `before`'s value of each key the import changed (`before` -> `after`),
    /// only where it still has the imported value (a later change stays).
    func revert(from after: [String: Any], to before: [String: Any]) {
        func same(_ a: Any?, _ b: Any?) -> Bool {
            switch (a, b) {
            case (nil, nil): return true
            case let (a?, b?): return (a as AnyObject).isEqual(b)
            default: return false
            }
        }
        for key in Set(after.keys).union(before.keys) where !same(after[key], before[key]) && same(values[key], after[key]) {
            values[key] = before[key]
        }
        save()
    }

    /// Where terminal links that don't belong to an ssh host open: Bratty, system (default), edge, ego.
    public var openLinksIn: String {
        get { get("openLinksIn") as? String ?? "system" }
        set { put("openLinksIn", newValue) }
    }
    /// Links from ssh sessions open in an Bratty tab through the host; off: `openLinksIn`. Default on.
    public var sshLinksInBrowser: Bool {
        get { get("sshLinksInBrowser") as? Bool ?? true }
        set { put("sshLinksInBrowser", newValue) }
    }
    /// The user's own sites that never open in Bratty, on top of the Microsoft ones.
    public var externalSites: [String] {
        get { get("externalSites") as? [String] ?? [] }
        set { put("externalSites", newValue) }
    }
    /// The sidebar lists tmux sessions under their workspace. Default on.
    public var tmuxVisibility: Bool {
        get { get("tmuxVisibility") as? Bool ?? true }
        set { put("tmuxVisibility", newValue) }
    }
    /// A host's browser tab sends every address through the host (ssh -D). Off: only localhost. Default on.
    public var sshBrowserProxy: Bool {
        get { get("sshBrowserProxy") as? Bool ?? true }
        set { put("sshBrowserProxy", newValue) }
    }
    /// The user's app colors: token key -> ["light" / "dark": "#rrggbb"]. Entries that aren't a
    /// 6-digit hex string are ignored.
    public var colorOverrides: [String: [String: String]] {
        get {
            (get("colorOverrides") as? [String: Any] ?? [:]).compactMapValues { entry in
                let sides = (entry as? [String: Any] ?? [:]).compactMapValues { v in
                    (v as? String).flatMap { Self.hex($0) == nil ? nil : $0 }
                }
                return sides.isEmpty ? nil : sides
            }
        }
        set {
            put("colorOverrides", newValue.isEmpty ? nil : newValue)
            loadColorOverrides()
        }
    }

    static func hex(_ s: String) -> UInt32? {
        let h = s.hasPrefix("#") ? s.dropFirst() : Substring(s)
        guard h.count == 6, h.allSatisfy(\.isHexDigit) else { return nil }
        return UInt32(h, radix: 16)
    }

    private func loadColorOverrides() {
        BrattyTokens.ColorOverrides.shared.replace(colorOverrides.mapValues {
            BrattyTokens.ColorOverride(light: $0["light"].flatMap(Self.hex), dark: $0["dark"].flatMap(Self.hex))
        })
    }

    public var appearance: Appearance {
        get { (get("appearance") as? String).flatMap(Appearance.init) ?? .system }
        set { put("appearance", newValue.rawValue) }
    }
    /// The sidebar takes the terminal's background instead of the translucent Nord surface.
    public var sidebarMatchesTerminal: Bool {
        get { get("sidebarMatchesTerminal") as? Bool ?? false }
        set { put("sidebarMatchesTerminal", newValue) }
    }
    /// Ask before quitting while something runs (Ghostty's confirm). Default on.
    public var warnBeforeQuit: Bool {
        get { get("warnBeforeQuit") as? Bool ?? true }
        set { put("warnBeforeQuit", newValue) }
    }
    /// Plain shell panes show their last output again after a relaunch (saved at quit, privately). Default on.
    public var restoreScrollback: Bool {
        get { get("restoreScrollback") as? Bool ?? true }
        set { put("restoreScrollback", newValue) }
    }
    /// ssh in a pane keeps its connection open for Bratty's file tools (OpenSSH ControlMaster). Default on;
    /// read when a pane is made, so a change applies to new panes.
    public var sshConnectionSharing: Bool {
        get { get("sshConnectionSharing") as? Bool ?? true }
        set { put("sshConnectionSharing", newValue) }
    }
    /// A new tab or split in an ssh workspace connects to the same host. Default on.
    public var sshFollowNewTabs: Bool {
        get { get("sshFollowNewTabs") as? Bool ?? true }
        set { put("sshFollowNewTabs", newValue) }
    }
    /// How often background panes draw. Default balanced (250 ms unfocused, 1 s relaxed).
    public var drawRate: DrawRate {
        get { (get("drawRate") as? String).flatMap(DrawRate.init) ?? .balanced }
        set { put("drawRate", newValue.rawValue) }
    }
    /// A new pane's environment drops secret-looking variables (`Controller.secretNames`). Default off.
    public var hideSecrets: Bool {
        get { get("hideSecrets") as? Bool ?? false }
        set { put("hideSecrets", newValue) }
    }
    /// Comma-separated names `hideSecrets` never drops.
    public var secretsKeep: String {
        get { get("secretsKeep") as? String ?? "ANTHROPIC_API_KEY" }
        set { put("secretsKeep", newValue) }
    }
    /// A local pane reports itself as Ghostty (TERM=xterm-ghostty) instead of xterm-256color. Default off.
    public var reportAsGhostty: Bool {
        get { get("reportAsGhostty") as? Bool ?? false }
        set { put("reportAsGhostty", newValue) }
    }
    /// The sidebar's context size turns to the warning color from this many tokens; 0 = off.
    public var contextWarnAt: Int {
        get { get("contextWarnAt") as? Int ?? 0 }
        set { put("contextWarnAt", newValue) }
    }
    /// The remote file panel shows by itself while the focused pane runs ssh. Default on.
    public var remoteFilesAutoOpen: Bool {
        get { get("remoteFilesAutoOpen") as? Bool ?? true }
        set { put("remoteFilesAutoOpen", newValue) }
    }
    /// System notification sound: nil = none (Bratty's default), "default", or a sound name.
    public var notificationSound: String? {
        get { get("notificationSound") as? String }
        set { put("notificationSound", newValue) }
    }
    /// Every pane shows its tab bar, one tab or more (cmux's default); off: only with two or more tabs.
    public var tabBarWithOneTab: Bool {
        get { get("tabBarWithOneTab") as? Bool ?? true }
        set { put("tabBarWithOneTab", newValue) }
    }
    /// The Dock icon while Bratty runs (an `AppIcons` id). Unknown ids read as the default.
    public var appIcon: String {
        get { (get("appIcon") as? String).flatMap { id in AppIcons.all.contains { $0.id == id } ? id : nil } ?? AppIcons.defaultID }
        set { put("appIcon", newValue) }
    }
    /// Unread count on the Dock icon. Default off.
    public var dockBadge: Bool {
        get { get("dockBadge") as? Bool ?? false }
        set { put("dockBadge", newValue) }
    }
    /// The ring around a pane with an unread alert. Default on.
    public var unreadRing: Bool {
        get { get("unreadRing") as? Bool ?? true }
        set { put("unreadRing", newValue) }
    }
    /// Remind (the row's glyph breathes) after a done / needs-input row goes unattended this
    /// many minutes; 0 = off. Default 3 (a saved value is kept).
    public var remindAfterMinutes: Int {
        get { get("remindAfterMinutes") as? Int ?? 3 }
        set { put("remindAfterMinutes", newValue) }
    }
    /// Also post a notification when a row starts breathing. Default off.
    public var remindNotification: Bool {
        get { get("remindNotification") as? Bool ?? false }
        set { put("remindNotification", newValue) }
    }
    /// × on a turn: ask (default), or the choice its card's "Don't ask again" remembered.
    public var removeAction: RemoveAction {
        get { (get("removeAction") as? String).flatMap(RemoveAction.init) ?? .ask }
        set { put("removeAction", newValue.rawValue) }
    }
    /// bratty-only shortcuts the user changed: action id -> "cmd+shift+u".
    public var shortcuts: [String: String] {
        get { get("shortcuts") as? [String: String] ?? [:] }
        set { put("shortcuts", newValue) }
    }
    /// When the cmux import ran (nil: never), and whether the first-launch offer was made.
    public var cmuxImportedAt: Date? {
        get { get("cmuxImportedAt") as? Date }
        set { put("cmuxImportedAt", newValue) }
    }
    public var cmuxOffered: Bool {
        get { get("cmuxOffered") as? Bool ?? false }
        set { put("cmuxOffered", newValue) }
    }
}

/// "cmd+shift+u" -> (key equivalent, modifiers) for an NSMenuItem.
func parseShortcut(_ s: String) -> (String, NSEvent.ModifierFlags)? {
    var mods: NSEvent.ModifierFlags = []
    var key: String?
    for part in s.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init) {
        switch part {
        case "cmd", "command", "super": mods.insert(.command)
        case "shift": mods.insert(.shift)
        case "opt", "option", "alt": mods.insert(.option)
        case "ctrl", "control": mods.insert(.control)
        case "": key = "+"
        default: key = part
        }
    }
    guard var k = key else { return nil }
    let named: [String: Int] = ["←": NSLeftArrowFunctionKey, "→": NSRightArrowFunctionKey, "↑": NSUpArrowFunctionKey,
                                "↓": NSDownArrowFunctionKey, "left": NSLeftArrowFunctionKey, "right": NSRightArrowFunctionKey,
                                "up": NSUpArrowFunctionKey, "down": NSDownArrowFunctionKey]
    if let f = named[k], let u = UnicodeScalar(f) { k = String(Character(u)) }
    if k == "\r" || k == "enter" || k == "return" { k = "\r" }
    guard k.count == 1 else { return nil }
    return (k, mods)
}
