import AppKit
import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

/// Shared look of the Steps, Session info and Terminals pages. Token colors only.

/// What a page shows when it has no rows of its own.
public enum InspectorState: Equatable, Sendable {
    case loading, noSession, ready
    case failed(String)
}

struct InspectorStateView: View {
    let state: InspectorState
    var body: some View {
        VStack(spacing: T.Spacing.m) {
            switch state {
            case .loading:
                ProgressView().controlSize(.small)
                InspectorNote("Reading the session...")
            case .noSession:
                InspectorNote("No session in this workspace yet.")
            case .failed(let why):
                Image(systemName: "exclamationmark.triangle").foregroundStyle(T.Colors.stateFailed.color)
                InspectorNote(why)
            case .ready:
                EmptyView()
            }
        }
        .padding(T.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The calm gray line: explanations, and "this agent does not record that".
struct InspectorNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(T.Typography.body.font)
            .foregroundStyle(T.Colors.textSecondary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct InspectorTitle: View {
    let title: String
    var trailing: String? = nil
    var copy: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: T.Spacing.m) {
            Text(title).font(T.Typography.sheetTitle.font).foregroundStyle(T.Colors.textPrimary.color)
            Spacer(minLength: T.Spacing.m)
            if let trailing {
                Text(trailing).font(T.Typography.body.font).foregroundStyle(T.Colors.textSecondary.color)
            }
            if let copy {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copy, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.plain)
                    .foregroundStyle(T.Colors.textSecondary.color)
                    .help("Copy")
                    .accessibilityLabel("Copy \(title)")
            }
        }
        .padding(.top, T.Spacing.l)
    }
}

struct InspectorPair: Identifiable, Sendable {
    let key: String
    let value: String
    var mono = false
    var id: String { key }
}

struct InspectorKeyValues: View {
    let rows: [InspectorPair]
    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: T.Spacing.l, verticalSpacing: T.Spacing.s) {
            ForEach(rows) { row in
                GridRow {
                    Text(row.key).font(T.Typography.body.font).foregroundStyle(T.Colors.textSecondary.color)
                        .fixedSize()
                    Text(row.value)
                        .font(row.mono ? .system(size: T.Typography.body.size, design: .monospaced) : T.Typography.body.font)
                        .foregroundStyle(T.Colors.textPrimary.color)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

struct InspectorCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: T.Radius.row).strokeBorder(T.Colors.border.color))
    }
}

struct InspectorStat: Identifiable, Sendable {
    let label: String
    let value: String
    var swatch: Int? = nil
    var id: String { label }
}

/// Category colors (context bar, waterfall), from the themed workspace accents.
func inspectorSwatch(_ index: Int) -> Color {
    let order = [5, 1, 4, 0, 3, 2, 6, 7]
    return T.Colors.workspaceAccents[order[index % order.count]].color
}

struct InspectorStats: View {
    let stats: [InspectorStat]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: T.Spacing.m, alignment: .top)],
                  alignment: .leading, spacing: T.Spacing.m) {
            ForEach(stats) { stat in
                VStack(alignment: .leading, spacing: T.Spacing.xs) {
                    Text(stat.label).font(T.Typography.rowMeta.font).foregroundStyle(T.Colors.textSecondary.color)
                    HStack(alignment: .firstTextBaseline, spacing: T.Spacing.xs) {
                        if let swatch = stat.swatch {
                            RoundedRectangle(cornerRadius: T.Radius.accentChip).fill(inspectorSwatch(swatch)).frame(width: 8, height: 8)
                        }
                        Text(stat.value).font(T.Typography.sheetTitle.font).monospacedDigit()
                            .foregroundStyle(T.Colors.textPrimary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(T.Spacing.m)
                .frame(maxWidth: .infinity, minHeight: 56, maxHeight: .infinity, alignment: .topLeading)
                .modifier(InspectorCard())
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// A row that opens. The body is built only while open, so thousands of closed rows stay cheap.
struct InspectorDisclosure<Content: View>: View {
    let title: String
    var trailing: String = ""
    var mono = true
    var initiallyOpen = false
    @ViewBuilder var content: () -> Content
    @State private var toggled = false

    var body: some View {
        let open = toggled != initiallyOpen
        VStack(alignment: .leading, spacing: 0) {
            Button { toggled.toggle() } label: {
                HStack(spacing: T.Spacing.m) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(T.Typography.rowMeta.font).frame(width: 12)
                    Text(title)
                        .font(mono ? .system(size: T.Typography.body.size, design: .monospaced) : T.Typography.body.font)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: T.Spacing.m)
                    Text(trailing).font(T.Typography.rowMeta.font).monospacedDigit()
                        .foregroundStyle(T.Colors.textSecondary.color).lineLimit(1).fixedSize()
                }
                .foregroundStyle(T.Colors.textPrimary.color)
                .padding(.horizontal, T.Spacing.l)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "open" : "closed")
            if open {
                content()
                    .padding([.horizontal, .bottom], T.Spacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .modifier(InspectorCard())
    }
}

/// Long recorded text (prompt section, tool input, JSON). Capped so one huge value cannot stall layout.
struct InspectorCode: View {
    let text: String
    static let cap = 20_000
    var body: some View {
        Text(text.count > Self.cap ? String(text.prefix(Self.cap)) + "\n... (cut here; Copy has all of it)" : text)
            .font(.system(size: T.Typography.rowMeta.size, design: .monospaced))
            .foregroundStyle(T.Colors.textSecondary.color)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contextMenu {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
    }
}

/// Hairline table. First column takes the free width when `flexible` says so.
struct InspectorTable: View {
    let columns: [String]
    let rows: [[String]]
    var flexible = 0
    var trailingFrom: Int = .max

    var body: some View {
        Grid(horizontalSpacing: T.Spacing.m, verticalSpacing: T.Spacing.xs) {
            GridRow {
                ForEach(columns.indices, id: \.self) { i in cell(columns[i], i, header: true) }
            }
            hairline
            ForEach(rows.indices, id: \.self) { r in
                GridRow {
                    ForEach(columns.indices, id: \.self) { i in cell(i < rows[r].count ? rows[r][i] : "", i) }
                }
                hairline
            }
        }
    }

    private var hairline: some View {
        Rectangle().fill(T.Colors.border.color).frame(height: 1).gridCellColumns(max(columns.count, 1))
    }

    private func cell(_ text: String, _ i: Int, header: Bool = false) -> some View {
        Text(text)
            .font(header ? T.Typography.rowMeta.font : T.Typography.body.font)
            .monospacedDigit()
            .foregroundStyle(header ? T.Colors.textSecondary.color : T.Colors.textPrimary.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: i == flexible ? .infinity : nil, alignment: i >= trailingFrom ? .trailing : .leading)
            .gridColumnAlignment(i >= trailingFrom ? .trailing : .leading)
    }
}

/// Text tabs with an underline, one row, scrolls when the panel is narrow.
struct InspectorTabs<Tab: Hashable & CaseIterable>: View where Tab.AllCases: RandomAccessCollection {
    @Binding var selection: Tab
    let title: (Tab) -> String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: T.Spacing.l) {
                ForEach(Array(Tab.allCases), id: \.self) { tab in
                    Button { selection = tab } label: {
                        Text(title(tab))
                            .font(T.Typography.windowTitle.font)
                            .foregroundStyle(tab == selection ? T.Colors.textPrimary.color : T.Colors.textSecondary.color)
                            .padding(.vertical, T.Spacing.m)
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(tab == selection ? T.Colors.textSecondary.color : .clear).frame(height: 2)
                            }
                            .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == selection ? .isSelected : [])
                }
            }
            .padding(.horizontal, T.Spacing.l)
        }
    }
}

// MARK: - Formats

enum InspectorFormat {
    static func duration(_ seconds: Double?) -> String {
        guard let s = seconds, s >= 0 else { return "" }
        if s < 1 { return "\(Int((s * 1000).rounded()))ms" }
        if s < 60 { return String(format: "%.1fs", s) }
        if s < 3600 { return "\(Int(s) / 60)m \(Int(s) % 60)s" }
        return "\(Int(s) / 3600)h \(Int(s) % 3600 / 60)m"
    }
    static func compact(_ n: Int) -> String {
        if n < 1000 { return "\(n)" }
        if n < 1_000_000 { return String(format: "%.1fK", Double(n) / 1000) }
        return String(format: "%.1fM", Double(n) / 1_000_000)
    }
    static func bytes(_ n: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) }
}
