import AppKit
import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

// Settings > Appearance > Theme: search, filters, previews drawn as small windows, and a live
// preview of the whole app while pointing at or arrowing through the cards.

public enum ThemeFilter: String, CaseIterable {
    case all = "All", neutral = "Neutral", blue = "Blue", warm = "Warm", highContrast = "High contrast"

    /// Sorted by the terminal background's tint; a gray one with a cream foreground counts as warm too.
    public func matches(_ p: ThemePalette) -> Bool {
        let bg = Self.tint(p.background), fg = Self.tint(p.foreground)
        let gray = bg.chroma < 0.028
        switch self {
        case .all: return true
        case .neutral: return gray
        case .blue: return !gray && (175..<285).contains(bg.hue)
        case .warm: return (!gray && (bg.hue < 75 || bg.hue >= 300)) || (gray && fg.chroma > 0.08 && fg.hue < 75)
        case .highContrast: return Self.contrast(p.background, p.foreground) >= 11
        }
    }

    static func tint(_ color: NSColor) -> (hue: CGFloat, chroma: CGFloat) {
        let c = color.usingColorSpace(.sRGB) ?? color
        let rgb = [c.redComponent, c.greenComponent, c.blueComponent]
        return (c.hueComponent * 360, rgb.max()! - rgb.min()!)
    }

    public static func contrast(_ a: NSColor, _ b: NSColor) -> Double {
        func luminance(_ color: NSColor) -> Double {
            let c = color.usingColorSpace(.sRGB) ?? color
            let l = [c.redComponent, c.greenComponent, c.blueComponent].map { v -> Double in
                let x = Double(v)
                return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
        }
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

extension BrattyController {
    /// Shows `theme` on every surface without writing Bratty's config; nil puts the configured one back.
    public func previewTheme(_ theme: String?) {
        runtime.reloadConfig(overrides: theme.map { ["theme = \($0)"] } ?? [])
        afterConfigReload()
    }
}

struct ThemeSection: View {
    @Bindable var model: SettingsModel
    @State var query = ""
    @State var filter = ThemeFilter.all
    /// Scrolls the pane to a card the arrow keys reached.
    var reveal: (String) -> Void = { _ in }
    @State private var hovered: String?
    @State private var cursor: String?
    @State private var previewing: String?
    @State private var columns = 3
    @FocusState private var gridFocused: Bool

    private var selected: String { model.galleryDark ? model.darkTheme : model.lightTheme }

    private var names: [String] {
        (model.galleryDark ? BrattyThemes.dark : BrattyThemes.light).filter { name in
            (query.isEmpty || ThemeCard.displayName(name).localizedCaseInsensitiveContains(query))
                && (filter == .all || model.palette(name).map(filter.matches) == true)
        }
    }

    var body: some View {
        Section {
            Picker("Theme for", selection: $model.galleryDark) {
                Text("Light mode \u{00B7} \(SettingsModel.themeLabel(model.lightTheme))").tag(false)
                Text("Dark mode \u{00B7} \(SettingsModel.themeLabel(model.darkTheme))").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            TextField("Search themes", text: $query, prompt: Text("Search themes"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .onKeyPress(.downArrow) { gridFocused = true; move(0); return .handled }
            Picker("Filter", selection: $filter) {
                ForEach(ThemeFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            grid
        } header: {
            Text("Theme")
        } footer: {
            HelpText("Point at a theme or use the arrow keys to try it on the whole app; click or press Return to keep it, Esc to go back. Light mode uses \(SettingsModel.themeLabel(model.lightTheme)), dark mode uses \(SettingsModel.themeLabel(model.darkTheme)).")
        }
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: ThemeCard.size.width, maximum: ThemeCard.size.width), spacing: 12)], spacing: 14) {
            ForEach(names, id: \.self) { name in
                ThemeCard(name: name, palette: model.palette(name), selected: name == selected,
                          pointed: name == (hovered ?? cursor), hover: { inside in
                    if inside { hovered = name } else if hovered == name { hovered = nil }
                }) { apply(name) }
                .id(name)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .settingsRow("theme")
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columns = max(1, Int(($0 + 12) / (ThemeCard.size.width + 12))) }
        .focusable()
        .focused($gridFocused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-columns); return .handled }
        .onKeyPress(.downArrow) { move(columns); return .handled }
        .onKeyPress(.return) { if let cursor { apply(cursor) }; return .handled }
        .onKeyPress(.escape) { cursor = nil; hovered = nil; return .handled }
        .onChange(of: gridFocused) { _, focused in if !focused { cursor = nil } }
        // The short wait keeps a sweep across the grid from reloading every pane at each card.
        .task(id: hovered ?? cursor) {
            try? await Task.sleep(for: .milliseconds(90))
            if !Task.isCancelled { show(hovered ?? cursor) }
        }
        .onDisappear { show(nil) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
            hovered = nil; cursor = nil; show(nil)
        }
    }

    private func move(_ step: Int) {
        let list = names
        guard !list.isEmpty else { return }
        hovered = nil
        let at = list.firstIndex(of: cursor ?? selected)
        cursor = list[min(max((at ?? 0) + (at == nil ? 0 : step), 0), list.count - 1)]
        if let cursor { reveal(cursor) }
    }

    private func show(_ name: String?) {
        guard name != previewing else { return }
        previewing = name
        model.controller?.previewTheme(name)
    }

    private func apply(_ name: String) {
        cursor = nil; hovered = nil; previewing = nil
        model.chooseTheme(name)
    }
}

struct ThemeCard: View {
    let name: String
    let palette: ThemePalette?
    let selected: Bool
    var pointed = false
    var hover: (Bool) -> Void = { _ in }
    let action: () -> Void
    static let size = CGSize(width: 184, height: 112)

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                preview
                    .frame(width: Self.size.width, height: Self.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(selected || pointed ? T.Colors.accent.color : T.Colors.textPrimary.color.opacity(0.14),
                                          lineWidth: selected ? 2.5 : 1))
                Text(Self.displayName(name))
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected || pointed ? T.Colors.textPrimary.color : T.Colors.textSecondary.color)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: hover)
        .help(name)
        .accessibilityLabel("\(Self.displayName(name)) theme")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    static func displayName(_ n: String) -> String {
        switch n {
        case "Dark Modern": return "VS Code Dark Modern"
        case "OneDark-Pro": return "One Dark Pro"
        default: return n.replacingOccurrences(of: "iTerm2 ", with: "").replacingOccurrences(of: "TokyoNight", with: "Tokyo Night")
        }
    }

    @ViewBuilder private var preview: some View {
        if let p = palette { window(p) } else { T.Colors.textPrimary.color.opacity(0.08) }
    }

    /// A small window: sidebar strip, a prompt and colored output.
    private func window(_ p: ThemePalette) -> some View {
            // SWAP done: the card mixes its surfaces with ChromePalette, as the app's chrome does.
            func hex(_ c: NSColor) -> UInt32 { BrattySettings.hex(SettingsModel.hexString(c)) ?? 0 }
            let chrome = BrattyTokens.ChromePalette(.init(background: hex(p.background), foreground: hex(p.foreground),
                                                          ansi: p.ansi.mapValues(hex)))
            func color(_ v: UInt32) -> Color { Color(nsColor: TerminalColors.color(v)) }
            func ansi(_ i: Int) -> Color { Color(nsColor: p.ansi[i] ?? p.foreground) }
            let text = Color(nsColor: p.foreground)
            return HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 3) { ForEach(0..<3, id: \.self) { _ in Circle().fill(color(chrome.strongBorder)).frame(width: 5, height: 5) } }
                        .padding(.bottom, 3)
                    ForEach(0..<4, id: \.self) { row in
                        HStack(spacing: 4) {
                            Circle().fill(ansi([4, 2, 3, 5][row])).frame(width: 5, height: 5)
                            Capsule().fill(text.opacity(row == 0 ? 0.8 : 0.35)).frame(width: [24, 18, 26, 20][row], height: 3)
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 3).fill(row == 0 ? color(chrome.selected) : .clear))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 7)
                .padding(.horizontal, 4)
                .frame(width: 48, alignment: .leading)
                .background(color(chrome.sidebar))
                Rectangle().fill(color(chrome.hairline)).frame(width: 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(Text("~/app").foregroundStyle(ansi(4))) \(Text("\u{276F}").foregroundStyle(ansi(5))) git diff")
                    Text("@@ -3,2 +3,3 @@").foregroundStyle(ansi(6))
                    Text("- let n = 1").foregroundStyle(ansi(1))
                    Text("+ let n = 2").foregroundStyle(ansi(2))
                    Text("\(Text("warning").foregroundStyle(ansi(3))) 1 file")
                    Text("# ready").foregroundStyle(ansi(8))
                    Spacer(minLength: 0)
                }
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(text)
                .lineLimit(1)
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: p.background))
            }
    }
}
