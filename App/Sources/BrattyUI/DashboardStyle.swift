// The pieces every dashboard page shares (Agent Setup uses them too).
import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

// MARK: - Text, paths, numbers

extension View {
    func dashText(_ style: BrattyTokens.Typography.Style, _ color: BrattyTokens.DynamicColor = BrattyTokens.Colors.textPrimary) -> some View {
        font(style.font).foregroundStyle(color.color)
    }
}

/// `path` as the product shows it: "~/..." below the home folder.
enum DashPath {
    /// The pictures point this at their demo folder, so no temp path shows.
    nonisolated(unsafe) static var home = NSHomeDirectory()
    static func show(_ path: String) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

@MainActor func shortAge(_ date: Date?) -> String {
    guard let date else { return "" }
    return HistoryModel.age(date)
}

func shortCount(_ n: Int) -> String {
    n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1e6) : n >= 10_000 ? "\(n / 1000)k" : "\(n)"
}

/// A short age with the date in its tooltip.
struct AgeText: View {
    let date: Date?
    var width: CGFloat = 34

    var body: some View {
        Text(shortAge(date)).dashText(T.Typography.rowMeta, T.Colors.textTertiary).monospacedDigit().lineLimit(1)
            .frame(width: width, alignment: .trailing)
            .help(date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "")
    }
}

// MARK: - Motion and colors

enum DashMotion {
    @MainActor static var quick: Animation? { BrattyTokens.Motion.reduceMotion ? nil : .easeOut(duration: 0.16) }
}

enum DashColor {
    static let warning = BrattyTokens.Colors.warning
    static let added = BrattyTokens.Colors.stateDone
    static let removed = BrattyTokens.Colors.stateFailed
    static let link = BrattyTokens.Colors.stateNeedsInput
}

// MARK: - Agent identity

/// One identity per agent: its monogram or symbol and its own color. Never the color alone.
enum AgentIdentity {
    static func color(_ agent: String) -> BrattyTokens.DynamicColor {
        switch agent.lowercased() {
        case "claude": .init(light: 0xA2502B, dark: 0xE89C77)
        case "codex": .init(light: 0x1C7468, dark: 0x7FD1BF)
        case "omp": .init(light: 0x6E4AA8, dark: 0xC3A6EE)
        case "pi": .init(light: 0x2F66A8, dark: 0x8FBDEB)
        default: BrattyTokens.Colors.textSecondary
        }
    }

    static func name(_ agent: String) -> String {
        switch agent.lowercased() {
        case "claude": "Claude"
        case "codex": "Codex"
        case "omp": "omp"
        case "pi": "pi"
        default: agent.isEmpty ? "Agent" : agent.capitalized
        }
    }

    /// What stands in the square: an SF Symbol, or letters.
    static func symbol(_ agent: String) -> String? {
        switch agent.lowercased() {
        case "claude": "asterisk"
        case "codex": "chevron.left.forwardslash.chevron.right"
        default: nil
        }
    }

    static func monogram(_ agent: String) -> String {
        switch agent.lowercased() {
        case "omp": "om"
        case "pi": "\u{03C0}"
        default: String(agent.prefix(1)).uppercased()
        }
    }
}

/// The agent's mark in a small rounded square. `on: false` is an outline (the agent does not have it).
struct AgentMark: View {
    let agent: String
    var size: CGFloat = 20
    var on = true

    var body: some View {
        let color = on ? AgentIdentity.color(agent) : T.Colors.textTertiary
        Group {
            if let s = AgentIdentity.symbol(agent) {
                Image(systemName: s).font(.system(size: size * (s == "asterisk" ? 0.55 : 0.42), weight: .bold))
            } else {
                Text(AgentIdentity.monogram(agent)).font(.system(size: size * 0.52, weight: .bold, design: .rounded))
            }
        }
        .foregroundStyle(color.color)
        .frame(width: size, height: size)
        .background(color.color.opacity(on ? 0.16 : 0), in: RoundedRectangle(cornerRadius: size * 0.28))
        .overlay {
            if !on {
                RoundedRectangle(cornerRadius: size * 0.28)
                    .strokeBorder(T.Colors.border.color, style: StrokeStyle(lineWidth: 1, dash: [2.5, 2]))
            }
        }
        .help(AgentIdentity.name(agent))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AgentIdentity.name(agent) + (on ? "" : ", off"))
    }
}

// MARK: - Surfaces

/// A grouped surface: elevated fill, hairline edge.
struct Card<Content: View>: View {
    var padding: CGFloat = BrattyTokens.Spacing.xl
    var edge: BrattyTokens.DynamicColor = BrattyTokens.Colors.separator
    @ViewBuilder var content: Content

    var body: some View {
        content.padding(padding).cardSurface(edge: edge)
    }
}

extension View {
    func cardSurface(edge: BrattyTokens.DynamicColor = BrattyTokens.Colors.separator, radius: CGFloat = 10) -> some View {
        background(BrattyTokens.Colors.elevatedBackground.color, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(edge.color, lineWidth: 1))
    }

    /// Row and card hover: a neutral wash.
    func hoverWash(_ hovering: Bool, radius: CGFloat = 6) -> some View {
        background(hovering ? BrattyTokens.Colors.rowHover.color : .clear, in: RoundedRectangle(cornerRadius: radius))
    }
}

/// A hairline in the separator color (the system Divider reads white on dark surfaces).
struct Hairline: View {
    var vertical = false
    var body: some View {
        Rectangle().fill(T.Colors.separator.color)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .accessibilityHidden(true)
    }
}

// MARK: - Search

struct SearchField: View {
    @Binding var text: String
    var prompt = "Search"
    /// Pass one when the page moves focus itself.
    var focus: FocusState<Bool>.Binding?
    @FocusState private var own: Bool

    var body: some View {
        let focus = focus ?? $own
        HStack(spacing: T.Spacing.s) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium))
                .foregroundStyle(T.Colors.textTertiary.color).accessibilityHidden(true)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(T.Typography.field.font)
                .focused(focus)
                .onExitCommand { text = ""; focus.wrappedValue = false }
                .accessibilityLabel(prompt)
            if text.isEmpty {
                Text("\u{2318}F").dashText(T.Typography.rowMeta, T.Colors.textTertiary).accessibilityHidden(true)
            } else {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(T.Colors.textTertiary.color)
                }
                .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, T.Spacing.m + 1).frame(height: 28)
        .background(T.Colors.elevatedBackground.color, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7)
            .strokeBorder((focus.wrappedValue ? T.Colors.focusRing : T.Colors.border).color, lineWidth: focus.wrappedValue ? 2 : 1))
        .background {
            Button("Search") { focus.wrappedValue = true }.keyboardShortcut("f", modifiers: .command)
                .opacity(0).accessibilityHidden(true)
        }
    }
}

// MARK: - Pills

struct StatusPill: View {
    enum Tone { case neutral, accent, good, warn, bad, info }
    let text: String
    var symbol: String?
    var tone = Tone.neutral

    var body: some View {
        let color: BrattyTokens.DynamicColor = switch tone {
        case .neutral: T.Colors.textSecondary
        case .accent: T.Colors.accent
        case .good: DashColor.added
        case .warn: DashColor.warning
        case .bad: T.Colors.stateFailed
        case .info: DashColor.link
        }
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .bold)).accessibilityHidden(true) }
            Text(text).font(T.Typography.rowMeta.font.weight(.medium)).monospacedDigit()
        }
        .foregroundStyle(color.color)
        .padding(.horizontal, 7).frame(height: 18)
        .background(color.color.opacity(0.13), in: Capsule())
        .lineLimit(1).fixedSize()
    }
}

// MARK: - Buttons

/// One filled primary per context, the others quiet; a destructive confirm is red.
struct DashButtonStyle: ButtonStyle {
    enum Kind { case primary, quiet, destructive }
    var kind = Kind.quiet
    var small = false

    func makeBody(configuration: Configuration) -> some View { Face(style: self, configuration: configuration) }

    struct Face: View {
        let style: DashButtonStyle
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            // A primary that cannot be pressed yet reads as a quiet button, not a faded accent.
            let filled = style.kind != .quiet && enabled
            let fill = style.kind == .destructive ? T.Colors.stateFailed : T.Colors.accent
            configuration.label
                .font(.system(size: style.small ? 11 : 12, weight: .medium)).lineLimit(1)
                .foregroundStyle((filled ? T.Colors.onAccent : T.Colors.textPrimary).color)
                .padding(.horizontal, style.small ? 8 : 12).frame(height: style.small ? 22 : 28)
                .background {
                    let shape = RoundedRectangle(cornerRadius: style.small ? 5 : 7)
                    if filled {
                        shape.fill(fill.color)
                    } else {
                        shape.fill(T.Colors.elevatedBackground.color)
                        shape.fill((hovering ? T.Colors.controlHover : T.Colors.controlHover.opacity(0)).color)
                        shape.strokeBorder(T.Colors.border.color, lineWidth: 1)
                    }
                }
                .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : hovering && filled ? 0.9 : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

extension ButtonStyle where Self == DashButtonStyle {
    static var dashPrimary: DashButtonStyle { .init(kind: .primary) }
    static var dashQuiet: DashButtonStyle { .init() }
    static var dashDestructive: DashButtonStyle { .init(kind: .destructive) }
    static var dashSmall: DashButtonStyle { .init(small: true) }
    static var dashSmallPrimary: DashButtonStyle { .init(kind: .primary, small: true) }
}

// MARK: - Page chrome

/// The large page title with the page's actions on the right. The top padding clears the titlebar.
struct PageHeader<Actions: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: T.Spacing.m) {
            VStack(alignment: .leading, spacing: T.Spacing.xxs) {
                Text(title).dashText(T.Typography.pageTitle).accessibilityAddTraits(.isHeader)
                if let subtitle { Text(subtitle).dashText(T.Typography.rowSubtitle, T.Colors.textSecondary).monospacedDigit() }
            }
            .lineLimit(1)
            Spacer(minLength: T.Spacing.l)
            actions.buttonStyle(.dashQuiet)
        }
        .padding(.horizontal, T.Spacing.xxl).padding(.top, T.Spacing.xxxl).padding(.bottom, T.Spacing.l)
    }
}

struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text).dashText(T.Typography.sectionHeader, T.Colors.textTertiary).accessibilityAddTraits(.isHeader)
    }
}

struct EmptyState<Action: View>: View {
    let symbol: String, title: String, text: String
    @ViewBuilder var action: Action

    var body: some View {
        VStack(spacing: T.Spacing.m) {
            Image(systemName: symbol).font(.system(size: 24, weight: .light)).foregroundStyle(T.Colors.textSecondary.color)
                .frame(width: 60, height: 60).cardSurface(radius: 16)
                .padding(.bottom, T.Spacing.s)
                .accessibilityHidden(true)
            Text(title).dashText(T.Typography.sheetTitle)
            Text(text).dashText(T.Typography.sheetBody, T.Colors.textSecondary).multilineTextAlignment(.center)
                .frame(maxWidth: 380)
            action.padding(.top, T.Spacing.s)
        }
        .padding(T.Spacing.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The floating bar for what is checked: count, actions, clear. Place it at the bottom of the list.
struct BulkBar<Actions: View>: View {
    let text: String
    let clear: () -> Void
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: T.Spacing.m) {
            Text(text).dashText(T.Typography.rowTitle).monospacedDigit().lineLimit(1)
            Hairline(vertical: true).frame(height: 18)
            actions.buttonStyle(.dashQuiet)
            Button(action: clear) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(T.Colors.textTertiary.color)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Clear selection").help("Clear selection (Esc)")
        }
        .padding(.leading, T.Spacing.xl).padding(.trailing, T.Spacing.l).frame(height: 46)
        .cardSurface(edge: T.Colors.border, radius: 12)
        .shadow(color: .black.opacity(0.22), radius: 16, y: 6)
        .padding(T.Spacing.xl)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// An open agent's state as a pill.
struct LiveStatePill: View {
    let state: LiveRow.State
    var body: some View {
        switch state {
        case .needsYou: StatusPill(text: "Waiting for you", symbol: "questionmark", tone: .info)
        case .failed: StatusPill(text: "Failed", symbol: "xmark", tone: .bad)
        case .working: StatusPill(text: "Working", tone: .good)
        case .done: StatusPill(text: "Finished")
        case .idle: StatusPill(text: "Idle")
        }
    }
}
