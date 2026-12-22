import AppKit
import BrattyHooks
import BrattyTerminal
import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

// The Settings window's views: a section list on the left, one small view per section on the
// right. To add a setting, add its row to that section's view.

enum SettingsTab: CaseIterable {
    case appearance, colors, font, panes, notifications, ssh, browser, agents, privacy, importConfig
    var title: String {
        switch self {
        case .appearance: return "Appearance"
        case .colors: return "Colors"
        case .font: return "Font"
        case .panes: return "Panes & Tabs"
        case .notifications: return "Notifications"
        case .ssh: return "SSH & Remote"
        case .browser: return "Browser"
        case .agents: return "Agents"
        case .privacy: return "Privacy & Automation"
        case .importConfig: return "Import & Config"
        }
    }
    var symbol: String {
        switch self {
        case .appearance: return "paintpalette"
        case .colors: return "eyedropper"
        case .font: return "textformat"
        case .panes: return "rectangle.split.2x1"
        case .notifications: return "bell.badge"
        case .ssh: return "network"
        case .browser: return "globe"
        case .agents: return "sparkles"
        case .privacy: return "lock.shield"
        case .importConfig: return "square.and.arrow.down"
        }
    }
}

struct SettingsRootView: View {
    @Bindable var model: SettingsModel
    static let defaultSize = NSSize(width: 900, height: 640)
    static let minimumSize = NSSize(width: 760, height: 520)
    static let sidebarWidth: CGFloat = 200

    var body: some View {
        NavigationSplitView {
            List(SettingsTab.allCases, id: \.self,
                 selection: Binding(get: { model.tab }, set: { if let t = $0 { model.tab = t } })) { tab in
                Label(tab.title, systemImage: tab.symbol).tag(tab)
            }
            .safeAreaInset(edge: .top, alignment: .leading) {
                HStack(spacing: 6) {
                    BrattyMark().frame(width: 18)
                    Text("bratty").font(.system(size: 13, weight: .bold, design: .rounded))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
            }
            .navigationSplitViewColumnWidth(Self.sidebarWidth)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            SettingsDetailView(tab: model.tab, model: model)
        }
        .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
    }
}

struct SettingsDetailView: View {
    let tab: SettingsTab
    @Bindable var model: SettingsModel

    var body: some View {
        Group {
            switch tab {
            case .appearance: AppearanceSettings(model: model)
            case .colors: ColorsSettings(model: model)
            case .font: FontSettings(model: model)
            case .panes: PanesSettings(model: model)
            case .notifications: NotificationsSettings(model: model)
            case .ssh: SSHSettings(model: model)
            case .browser: BrowserSettings(model: model)
            case .agents: AgentsSettings(model: model)
            case .privacy: PrivacySettings(model: model)
            case .importConfig: ImportSettings(model: model)
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Row helpers

/// Where each setting's row was laid out, for `--settings` (nil in the app).
@MainActor
final class SettingsRowProbe {
    var rows: [String: [UUID: CGRect]] = [:]
}

private struct SettingsRowProbeKey: EnvironmentKey {
    static let defaultValue: SettingsRowProbe? = nil
}

extension EnvironmentValues {
    var settingsRowProbe: SettingsRowProbe? {
        get { self[SettingsRowProbeKey.self] }
        set { self[SettingsRowProbeKey.self] = newValue }
    }
}

private struct SettingsRowMark: ViewModifier {
    let key: String
    @Environment(\.settingsRowProbe) private var probe
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { probe?.rows[key, default: [:]][id] = $0 }
    }
}

extension View {
    /// Names the setting a row shows.
    func settingsRow(_ key: String) -> some View { modifier(SettingsRowMark(key: key)) }
}

/// The small secondary line under a row or a section.
struct HelpText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A row's title with its explanation.
struct RowLabel: View {
    let title: String
    let help: String
    init(_ title: String, _ help: String) { self.title = title; self.help = help }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            HelpText(help)
        }
    }
}

struct SettingToggle: View {
    let title: String
    let help: String
    let isOn: Bool
    let set: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { set($0) })) { RowLabel(title, help) }
    }

    init(_ title: String, _ help: String, _ isOn: Bool, _ set: @escaping (Bool) -> Void) {
        self.title = title; self.help = help; self.isOn = isOn; self.set = set
    }
}

// MARK: - Appearance

struct AppearanceSettings: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Picker(selection: Binding(get: { model.appearance }, set: { model.setAppearance($0) })) {
                    Text("System").tag(BrattySettings.Appearance.system)
                    Text("Light").tag(BrattySettings.Appearance.light)
                    Text("Dark").tag(BrattySettings.Appearance.dark)
                } label: {
                    RowLabel("Appearance", "Follow macOS or force light/dark.")
                }
                .pickerStyle(.segmented)
                .settingsRow("appearance")
                SettingToggle("Sidebar matches the terminal background", "Sidebar uses the terminal theme's background.",
                              model.sidebarMatch) { model.setSidebarMatch($0) }
                    .settingsRow("sidebarMatchesTerminal")
            }
            Section {
                Picker("Theme for", selection: $model.galleryDark) {
                    Text("Light mode · \(SettingsModel.themeLabel(model.lightTheme))").tag(false)
                    Text("Dark mode · \(SettingsModel.themeLabel(model.darkTheme))").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                LazyVGrid(columns: [GridItem(.adaptive(minimum: ThemeCard.size.width, maximum: ThemeCard.size.width), spacing: 12)], spacing: 12) {
                    ForEach(model.galleryDark ? BrattyThemes.dark : BrattyThemes.light, id: \.self) { name in
                        ThemeCard(name: name, palette: model.palette(name),
                                  selected: name == (model.galleryDark ? model.darkTheme : model.lightTheme)) {
                            model.chooseTheme(name)
                        }
                    }
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .settingsRow("theme")
            } header: {
                Text("Theme")
            } footer: {
                HelpText("Bratty follows the appearance: light mode uses \(SettingsModel.themeLabel(model.lightTheme)), dark mode uses \(SettingsModel.themeLabel(model.darkTheme)).")
            }
            AppIconSection(model: model)
                .settingsRow("appIcon")
        }
    }
}

struct ThemeCard: View {
    let name: String
    let palette: ThemePalette?
    let selected: Bool
    let action: () -> Void
    static let size = CGSize(width: 128, height: 70)
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                preview
                    .frame(width: Self.size.width, height: Self.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(selected ? T.Colors.accent.color : Color.primary.opacity(hover ? 0.25 : 0.12),
                                          lineWidth: selected ? 2 : 1))
                Text(Self.displayName(name))
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(name)
        .accessibilityLabel("\(Self.displayName(name)) theme")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    static func displayName(_ n: String) -> String {
        n.replacingOccurrences(of: "iTerm2 ", with: "").replacingOccurrences(of: "TokyoNight", with: "Tokyo Night")
    }

    @ViewBuilder var preview: some View {
        if let p = palette {
            ZStack(alignment: .topLeading) {
                Color(nsColor: p.background)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        ForEach([1, 2, 3, 4, 5, 6], id: \.self) { i in
                            Circle().fill(Color(nsColor: p.ansi[i] ?? p.foreground)).frame(width: 8, height: 8)
                        }
                    }
                    HStack(spacing: 4) {
                        Text("❯").foregroundStyle(Color(nsColor: p.ansi[5] ?? p.foreground))
                        Text("claude").foregroundStyle(Color(nsColor: p.foreground))
                    }
                    HStack(spacing: 4) {
                        Text("⏺").foregroundStyle(Color(nsColor: p.ansi[2] ?? p.foreground))
                        Text("Done.").foregroundStyle(Color(nsColor: p.foreground).opacity(0.75))
                    }
                }
                .font(.system(size: 10.5, design: .monospaced))
                .padding(9)
            }
        } else {
            Color.secondary.opacity(0.1)
        }
    }
}

// MARK: - Colors

struct ColorsSettings: View {
    @Bindable var model: SettingsModel

    private static let app: [(name: String, token: T.DynamicColor)] = [
        ("Sidebar background", T.Colors.sidebarBackground), ("Row hover", T.Colors.rowHover),
        ("Row selected", T.Colors.rowSelected), ("Text primary", T.Colors.textPrimary),
        ("Text secondary", T.Colors.textSecondary), ("Text tertiary", T.Colors.textTertiary),
        ("Accent", T.Colors.accent), ("Separator", T.Colors.separator),
        ("Needs input", T.Colors.stateNeedsInput), ("Done", T.Colors.stateDone), ("Failed", T.Colors.stateFailed),
    ] + zip(T.Colors.workspaceAccentNames, T.Colors.workspaceAccents).map { ("Workspace \($0.0)", $0.1) }

    private static let terminal: [(name: String, key: String)] =
        TerminalColors.named.map { ($0.name, $0.key) } + (0..<16).map { ("ANSI \($0)", "palette.\($0)") }

    var body: some View {
        let dark = model.galleryDark
        Form {
            Section {
                Picker("Colors for", selection: $model.galleryDark) {
                    Text("Light mode").tag(false)
                    Text("Dark mode").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .settingsRow("colorOverrides")
                ForEach(Self.app, id: \.name) { row in
                    let key = row.token.key ?? ""
                    ColorRow(name: row.name, color: model.appColor(row.token, dark: dark),
                             overridden: model.isOverridden(key, dark: dark),
                             set: { model.setAppColor(row.token, dark: dark, $0) },
                             reset: { model.resetAppColor(key, dark: dark) })
                }
            } header: {
                Text("App")
            } footer: {
                HelpText("Set per appearance. Translucent colors (rows, separator) keep their transparency. The sidebar color is not used while the sidebar matches the terminal.")
            }
            Section {
                ForEach(Self.terminal, id: \.key) { row in
                    ColorRow(name: row.name, color: model.terminalColors[row.key] ?? model.themeColor(row.key),
                             overridden: model.terminalColors[row.key] != nil,
                             set: { model.setTerminalColor(row.key, $0) },
                             reset: { model.resetTerminalColor(row.key) })
                }
            } header: {
                Text("Terminal").settingsRow("terminalColors")
            } footer: {
                HelpText("A terminal color applies to both light and dark themes, and stays when you choose another theme.")
            }
            Section {
                HStack {
                    Spacer()
                    Button("Reset All Colors") { model.resetAllColors() }
                        .help("Resets the app colors. Terminal colors reset row by row.")
                }
            } footer: {
                HelpText("Reset All Colors resets the app colors only. Reset terminal colors row by row.")
            }
        }
    }
}

struct ColorRow: View {
    let name: String
    let color: NSColor
    let overridden: Bool
    let set: (NSColor) -> Void
    let reset: () -> Void

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if overridden {
                    Text("Custom").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Button(action: reset) { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless)
                    .disabled(!overridden)
                    .help("Reset")
                    .accessibilityLabel("Reset \(name)")
                ColorPicker(name, selection: Binding(get: { Color(nsColor: color) }, set: { set(NSColor($0)) }),
                            supportsOpacity: false)
                    .labelsHidden()
            }
        } label: {
            Text(name)
        }
    }
}

// MARK: - Font

struct FontSettings: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 6) {
                        TextField("Search fonts", text: $model.fontQuery)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Search fonts")
                        List(model.filteredFamilies, id: \.self, selection: Binding(get: { model.fontFamily }, set: { if let f = $0 { model.chooseFont(f) } })) { f in
                            Text(f).font(.custom(f == BrattyFonts.embedded ? "Menlo" : f, size: 12.5)).lineLimit(1).tag(f)
                        }
                        .listStyle(.bordered(alternatesRowBackgrounds: false))
                        .frame(height: 150)
                        .accessibilityLabel("Font family")
                    }
                    .frame(width: 230)
                    .settingsRow("font-family")
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent("Size") {
                            Stepper(value: Binding(get: { model.fontSize }, set: { model.setFontSize($0) }), in: 8...32, step: 1) {
                                Text("\(Int(model.fontSize)) pt").monospacedDigit()
                            }
                            .accessibilityLabel("Font size")
                        }
                        .settingsRow("font-size")
                        Slider(value: Binding(get: { model.fontSize }, set: { model.setFontSize($0) }), in: 9...24, step: 1)
                            .accessibilityLabel("Font size")
                        HelpText("Fallbacks (for glyphs the font lacks, such as Nerd Font icons)")
                        ForEach(model.fallbacks, id: \.self) { f in
                            HStack {
                                Text("+ \(f)").font(.system(size: 12)).lineLimit(1)
                                Spacer()
                                Button { model.removeFallback(f) } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Remove fallback \(f)")
                            }
                        }
                        Menu("Add Fallback…") {
                            ForEach(model.families.filter { $0 != model.fontFamily && !model.fallbacks.contains($0) }, id: \.self) { f in
                                Button(f) { model.addFallback(f) }
                            }
                        }
                        .fixedSize()
                    }
                }
            } header: {
                Text("Font")
            } footer: {
                HelpText("Family and size apply to open panes.")
            }
            Section("Preview") {
                FontPreview(model: model)
            }
        }
    }
}

struct FontPreview: View {
    @Bindable var model: SettingsModel
    @Environment(\.colorScheme) private var scheme
    static let sample = "❯ claude \"한글 입력 테스트 — Hello, Bratty 0Oo1lI {}[]\""
    static let icons = "\u{F07C}  \u{E725}  \u{F418}  \u{E0A0} main  \u{F00C} 14 passed"

    var body: some View {
        let p = model.palette(scheme == .dark ? model.darkTheme : model.lightTheme)
        let font = Font(model.previewFont(size: CGFloat(model.fontSize)))
        VStack(alignment: .leading, spacing: 6) {
            Text(Self.sample).foregroundStyle(Color(nsColor: p?.foreground ?? .textColor))
            // Nerd Font icons only when a fallback can draw them (else they'd be boxes).
            if model.fallbacks.contains(where: { $0.localizedCaseInsensitiveContains("nerd") }) {
                Text(Self.icons).foregroundStyle(Color(nsColor: p?.ansi[2] ?? .systemGreen))
            }
            Text("⏺ Found it. createPartialRefund() never compares the amount.")
                .foregroundStyle(Color(nsColor: p?.foreground ?? .textColor).opacity(0.8))
        }
        .font(font)
        .lineLimit(1)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: p?.background ?? .textBackgroundColor)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Font preview")
    }
}

// MARK: - Panes & Tabs

struct PanesSettings: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                SettingToggle("Tab bar on panes with one tab", "Keeps the new-tab, split and browser buttons on every pane.",
                              model.tabBarWithOneTab) { model.setTabBarWithOneTab($0) }
                    .settingsRow("tabBarWithOneTab")
                Picker(selection: Binding(get: { model.drawRate }, set: { model.setDrawRate($0) })) {
                    Text("Full rate everywhere").tag(DrawRate.full)
                    Text("Balanced").tag(DrawRate.balanced)
                    Text("Maximum saving").tag(DrawRate.saving)
                } label: {
                    RowLabel("Background redraw rate",
                             "How often panes that are not focused, or every pane while Bratty is in the background, redraw. Open panes follow at once.")
                }
                .settingsRow("drawRate")
                SettingToggle("Restore terminal output after relaunch",
                              "Shell panes show their last output again. Saved privately at quit, deleted once shown.",
                              model.restoreScrollback) { model.setRestoreScrollback($0) }
                    .settingsRow("restoreScrollback")
                SettingToggle("Ask before quitting while something runs", "Confirms if a command or agent is still running.",
                              model.warnBeforeQuit) { model.setWarnBeforeQuit($0) }
                    .settingsRow("warnBeforeQuit")
                Picker(selection: Binding(get: { model.contextWarnAt }, set: { model.setContextWarnAt($0) })) {
                    Text("Off").tag(0)
                    Text("100k tokens").tag(100_000)
                    Text("150k tokens").tag(150_000)
                    Text("200k tokens").tag(200_000)
                    Text("500k tokens").tag(500_000)
                } label: {
                    RowLabel("Context warning: warn at", "The context size in a sidebar row changes color from this size up.")
                }
                .settingsRow("contextWarnAt")
                SettingToggle("Show tmux sessions", TmuxMonitor.settingNote,
                              model.tmuxVisibility) { model.setTmuxVisibility($0) }
                    .settingsRow("tmuxVisibility")
            }
        }
    }
}

// MARK: - Notifications

struct NotificationsSettings: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Picker(selection: Binding(get: { model.sound }, set: { model.setSound($0) })) {
                    ForEach(SettingsModel.sounds, id: \.self) { Text($0).tag($0) }
                } label: {
                    RowLabel("Sound", "Played when a pane you are not watching needs you.")
                }
                .settingsRow("notificationSound")
                SettingToggle("Unread count on the Dock icon", "Number of unread alerts on the Dock icon.",
                              model.dockBadge) { model.setDockBadge($0) }
                    .settingsRow("dockBadge")
                SettingToggle("Ring around a pane that needs you", "Outlines a pane that is waiting for you.",
                              model.unreadRing) { model.setUnreadRing($0) }
                    .settingsRow("unreadRing")
            }
            Section {
                Picker("Remind me after", selection: Binding(get: { model.remindAfter }, set: { model.setRemindAfter($0) })) {
                    Text("Off").tag(0)
                    ForEach([2, 3, 5, 10, 15], id: \.self) { Text("\($0) minutes").tag($0) }
                }
                .settingsRow("remindAfterMinutes")
                Toggle("Remind again via notification", isOn: Binding(get: { model.remindNotification }, set: { model.setRemindNotification($0) }))
                    .disabled(model.remindAfter == 0)
                    .settingsRow("remindNotification")
            } footer: {
                HelpText("Bratty notifies only for panes you aren’t looking at. A finished or waiting row you haven’t looked at gently breathes after the reminder delay.")
            }
        }
    }
}

// MARK: - SSH & Remote

struct SSHSettings: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                SettingToggle("Share SSH connections",
                              "ssh in a new pane keeps its login open, so Bratty can browse that host’s files without asking again.",
                              model.sshConnectionSharing) { model.setSSHConnectionSharing($0) }
                    .settingsRow("sshConnectionSharing")
                SettingToggle("New tabs and splits in an ssh workspace connect to the same host", "Turn off to get a local shell.",
                              model.sshFollowNewTabs) { model.setSSHFollowNewTabs($0) }
                    .settingsRow("sshFollowNewTabs")
                SettingToggle("Show Remote Files for SSH sessions", "The file panel opens by itself while the focused pane runs ssh.",
                              model.remoteFilesAutoOpen) { model.setRemoteFilesAutoOpen($0) }
                    .settingsRow("remoteFilesAutoOpen")
                SettingToggle("Report as Ghostty to local panes",
                              "New panes set TERM=xterm-ghostty unless your config sets term. New tabs and splits that start ssh keep xterm-256color; an ssh you type by hand may need TERM=xterm-256color ssh host.",
                              model.reportAsGhostty) { model.setReportAsGhostty($0) }
                    .settingsRow("reportAsGhostty")
            }
        }
    }
}

// MARK: - Browser

struct BrowserSettings: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Picker(selection: Binding(get: { model.openLinksIn }, set: { model.setOpenLinksIn($0) })) {
                    Text("System browser").tag("system")
                    Text("Bratty").tag("bratty")
                    Text("Microsoft Edge").tag("edge")
                    Text("ego lite").tag("ego")
                } label: {
                    RowLabel("Open links in", "Where a link clicked in a terminal opens. Links from ssh sessions follow the switch below. Microsoft sign-in and 365 never open in Bratty.")
                }
                .settingsRow("openLinksIn")
                SettingToggle("Open links from ssh sessions in Bratty, through the host",
                              "On: a link from an ssh session, and a new browser tab there, use the server\u{2019}s network in an Bratty tab, whatever \u{201C}Open links in\u{201D} says. Without a shared connection the tab asks before connecting. Microsoft sign-in and 365, and the sites listed below, open outside Bratty on this Mac\u{2019}s network. Off: these links follow \u{201C}Open links in\u{201D} on this Mac\u{2019}s network, and a localhost link then means this Mac.",
                              model.sshLinksInBrowser) { model.setSSHLinksInBrowser($0) }
                    .settingsRow("sshLinksInBrowser")
                TextField(text: Binding(get: { model.externalSites }, set: { model.setExternalSites($0) }),
                          prompt: Text("example.com, intranet.corp")) {
                    RowLabel("Sites that never open in Bratty", "Comma-separated host names; subdomains are included.")
                }
                .settingsRow("externalSites")
                SettingToggle("Send a host tab's traffic through the host",
                              "On: pages and their requests go through the host, and the server looks up their names. localhost reaches only the host's ports Bratty forwarded; every other localhost port is blocked, this Mac's included. A page that goes to a new localhost port asks first. WebRTC peer connections are off in host tabs. Off: only localhost goes through the host, everything else uses this Mac's network. While a host tab is open, other programs on this Mac can use the same connection.",
                              model.sshBrowserProxy) { model.setSSHBrowserProxy($0) }
                    .settingsRow("sshBrowserProxy")
                HelpText(model.sshShareStatus)
            }
            .task { await model.refreshSSHShareStatus() }
            Section("Web extensions") {
                WebExtensionsView()
                    .settingsRow("webExtensions")
            }
        }
    }
}

// MARK: - Agents

struct AgentsSettings: View {
    @Bindable var model: SettingsModel

    private var codexStatus: String {
        if model.codexHooksFromLmux { return "Installed by lmux: Update replaces them with Bratty’s." }
        if model.codexHooksNeedUpdate { return "Update available: this release listens to more events." }
        guard model.codexHooksInstalled else { return "Not installed: rows can’t show what Codex is doing." }
        if case .needsReview = model.codexTrust {
            return "Installed. Codex asks once to trust them: choose “Trust all and continue”."
        }
        return "Installed: states, alerts and History work."
    }

    /// The file is shown before anything is written or removed.
    private func agentFile(_ title: String, _ help: String, _ item: ManagedFile.Item, _ key: String) -> some View {
        LabeledContent {
            HStack {
                Button("Uninstall…") { model.controller?.presentAgentFile(item, install: false) }
                Button("Install…") { model.controller?.presentAgentFile(item, install: true) }
            }
        } label: {
            RowLabel(title, help)
        }
        .settingsRow(key)
    }

    var body: some View {
        Form {
            Section("Across agents") {
                AgentOverviewView()
            }
            Section {
                LabeledContent {
                    HStack {
                        if model.hooksInstalled || model.hooksNeedUpdate {
                            Button("Uninstall") { model.controller?.presentHooksSheet(install: false) }
                        }
                        Button(model.hooksInstalled || model.hooksNeedUpdate ? "Update" : "Install") { model.controller?.presentHooksSheet(install: true) }
                    }
                } label: {
                    RowLabel("Claude Code hooks",
                             model.hooksFromLmux ? "Installed by lmux: Update replaces them with Bratty’s."
                                : model.hooksNeedUpdate ? "Update available: this release listens to more events."
                                : model.hooksInstalled ? "Installed: states, alerts and History work."
                                : "Not installed: rows can’t show what Claude is doing.")
                }
                .settingsRow("claudeHooks")
                if model.codexFound {
                    LabeledContent {
                        HStack {
                            if model.codexHooksInstalled || model.codexHooksNeedUpdate {
                                Button("Uninstall") { model.controller?.presentHooksSheet(install: false, agent: .codex) }
                            }
                            Button(model.codexHooksInstalled || model.codexHooksNeedUpdate ? "Update" : "Install") {
                                model.controller?.presentHooksSheet(install: true, agent: .codex)
                            }
                        }
                    } label: {
                        RowLabel("Codex hooks", codexStatus)
                    }
                    .settingsRow("codexHooks")
                }
            }
            Section {
                agentFile("Bratty skill for Claude Code", "Teaches Claude Code the Bratty commands.", .claudeSkill, "claudeSkill")
                agentFile("Bratty skill for Codex", "The same skill in ~/.agents, for Codex and others.", .sharedSkill, "sharedSkill")
                agentFile("pi extension", "Shows pi’s status in the sidebar.", .piExtension, "piExtension")
            }
            Section {
                Picker(selection: Binding(get: { model.removeAction }, set: { model.setRemoveAction($0) })) {
                    Text("Ask").tag(BrattySettings.RemoveAction.ask)
                    Text("Remove").tag(BrattySettings.RemoveAction.remove)
                    Text("Remove and restore files").tag(BrattySettings.RemoveAction.removeAndRestoreFiles)
                } label: {
                    RowLabel("× on a Claude message", "Also ⌘Z after a send. Restoring files puts back the ones Claude edited with its own tools.")
                }
                .settingsRow("removeAction")
                SettingToggle("Allow agents to type into other panes",
                              "When on, any agent in any pane can type into every other pane, including panes running other agents or a shell. Leave off unless you need it.",
                              model.allowCrossPaneSend) { model.setAllowCrossPaneSend($0) }
                    .settingsRow("allowCrossPaneSend")
            }
            AgentInventorySection(model: model)
        }
    }
}

/// The place for an agent inventory in Settings ▸ Agents: a `Section` goes in this body.
struct AgentInventorySection: View {
    @Bindable var model: SettingsModel
    var body: some View {
        Section("Inventory") {
            AgentManagerView()
                .frame(height: 420)
                .settingsRow("agentInventory")
        }
        Section("Sync") {
            // A List has no height of its own inside a Form; this leaves it room under a preview.
            AgentSyncView()
                .frame(height: 520)
                .settingsRow("agentSync")
        }
    }
}

// MARK: - Privacy & Automation

struct PrivacySettings: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                SettingToggle("Hide secrets from panes",
                              "A new pane gets an empty value for variables named like KEY, SECRET, TOKEN, PASSWORD or CREDENTIAL. Open panes keep theirs. Names in Keep below are left alone; ANTHROPIC_API_KEY is kept so Claude Code keeps working.",
                              model.hideSecrets) { model.setHideSecrets($0) }
                    .settingsRow("hideSecrets")
                TextField("Keep", text: Binding(get: { model.secretsKeep }, set: { model.setSecretsKeep($0) }),
                          prompt: Text("ANTHROPIC_API_KEY"))
                    .settingsRow("secretsKeep")
            }
            Section {
                SettingToggle("Allow other apps to send input to Bratty",
                              "Lets scripts like Raycast or Hammerspoon use `bratty send`. Leave off unless you need it.",
                              model.allowExternalSend) { model.setAllowExternalSend($0) }
                    .settingsRow("allowExternalSend")
            }
        }
    }
}

// MARK: - Import & Config

struct ImportSettings: View {
    @Bindable var model: SettingsModel

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Button("Import from cmux…") { model.controller?.presentCmuxImport() }
                        .disabled(!model.cmuxFound)
                } label: {
                    RowLabel("cmux", model.cmuxFound ? "Bring over your theme, fonts, shortcuts and workspaces." : "No cmux setup found on this Mac.")
                }
                .settingsRow("cmux")
            }
            Section {
                LabeledContent {
                    Button("Open config file") { model.controller?.openConfigFile() }
                        .help(BrattyConfig.configFile.path)
                } label: {
                    RowLabel("Config file", "Theme, font and terminal colors as plain text (Ghostty syntax).")
                }
                .settingsRow("configFile")
            } footer: {
                HelpText("Everything here is also plain text in \(abbreviateHome(BrattyConfig.configFile.path)) (Ghostty syntax).")
            }
        }
    }
}
