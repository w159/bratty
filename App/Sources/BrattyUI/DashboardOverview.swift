import BrattyProjects
import BrattyTokens
import Charts
import SwiftUI

private typealias T = BrattyTokens

/// A day's figures, for the sparklines and the chart.
private struct DayFigures {
    var day: Date
    var sessions = 0, turns = 0, tokens = 0, repos = 0
}

/// A view of its own: the rows change with every title and tool call of an agent, and the page around
/// them adds up the usage of every repo.
private struct OverviewAgents: View {
    let model: DashboardModel
    let compact: Bool

    var body: some View {
        needsYou
        running
    }

    @ViewBuilder private var needsYou: some View {
        let rows = model.live.filter { $0.needsYou || $0.failed }
        if rows.isEmpty {
            HStack(spacing: T.Spacing.m) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(DashColor.added.color).accessibilityHidden(true)
                Text("Nothing needs you.").dashText(T.Typography.body, T.Colors.textSecondary)
            }
        } else {
            VStack(alignment: .leading, spacing: T.Spacing.m) {
                HStack(spacing: T.Spacing.m) {
                    Text("Needs you").dashText(T.Typography.sheetTitle).accessibilityAddTraits(.isHeader)
                    StatusPill(text: "\(rows.count)", tone: .accent)
                }
                ForEach(rows) { AgentCard(model: model, row: $0, compact: compact) }
            }
        }
    }

    private var running: some View {
        let live = model.live
        let rows = live.filter { $0.state == .working }, resting = live.filter { $0.state == .done || $0.state == .idle }
        return VStack(alignment: .leading, spacing: T.Spacing.m) {
            SectionTitle(text: "Working now")
            if rows.isEmpty {
                Card {
                    HStack(spacing: T.Spacing.l) {
                        Text("No agent is working right now.").dashText(T.Typography.body, T.Colors.textSecondary)
                        Spacer(minLength: 0)
                        Button("Start one from Projects") { model.page = .projects }.buttonStyle(.dashSmall)
                    }
                }
            }
            ForEach(rows) { AgentCard(model: model, row: $0, compact: compact) }
            if !resting.isEmpty {
                SectionTitle(text: "Open, not working").padding(.top, T.Spacing.m)
                ForEach(resting) { AgentCard(model: model, row: $0, compact: compact) }
            }
        }
    }
}

struct DashboardOverview: View {
    let model: DashboardModel
    @State private var picked: Date?
    @State private var width: CGFloat = 1100
    private var compact: Bool { width < 900 }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader(title: "Overview", subtitle: Date().formatted(.dateTime.weekday(.wide).month(.wide).day())) {}
            ScrollView {
                VStack(alignment: .leading, spacing: T.Spacing.xl) {
                    numbers
                    HStack(alignment: .top, spacing: T.Spacing.xl) {
                        VStack(alignment: .leading, spacing: T.Spacing.xl) {
                            OverviewAgents(model: model, compact: compact)
                            chart
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: T.Spacing.xl) {
                            attention
                            models
                        }
                        .frame(width: compact ? 270 : 320)
                    }
                }
                .padding(.horizontal, T.Spacing.xxl).padding(.bottom, T.Spacing.xxl)
                .frame(maxWidth: 1400, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    // MARK: Figures

    /// The last 14 days, oldest first.
    private var days: [DayFigures] {
        let usage = model.usage ?? .init()
        let known = model.repos.keys.map { ($0, usage.forRepo($0)) }
        var activeByDay: [String: Int] = [:]
        for (_, report) in known {
            for day in Set(report.days.filter { $0.turns > 0 }.map(\.day)) { activeByDay[day, default: 0] += 1 }
        }
        let byDay = Dictionary(grouping: usage.days, by: \.day)
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: Date())
        let key = DateFormatter()
        key.locale = Locale(identifier: "en_US_POSIX")
        key.dateFormat = "yyyy-MM-dd"
        let tokens = Dictionary(usage.tokensByDay(last: 14, now: Date()).map { (key.string(from: $0.day), $0.tokens) },
                                uniquingKeysWith: +)
        return (0..<14).reversed().compactMap { back in
            guard let day = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            let k = key.string(from: day), list = byDay[k] ?? []
            return DayFigures(day: day, sessions: list.reduce(into: Set<String>()) { $0.formUnion($1.sessions) }.count,
                              turns: list.reduce(0) { $0 + $1.turns }, tokens: tokens[k] ?? 0,
                              repos: activeByDay[k] ?? 0)
        }
    }

    /// Today against the average of the 7 days before it.
    private var numbers: some View {
        let days = days
        return HStack(spacing: T.Spacing.l) {
            figure("Sessions today", days, \.sessions)
            figure("Turns today", days, \.turns)
            figure("Tokens today", days, \.tokens, note: "+ \(shortCount(model.usage?.cacheRead(on: Date()) ?? 0)) read from cache")
            figure("Active repos", days, \.repos)
        }
    }

    /// Headroom above the highest day; a constant series sits in the middle, not along the top.
    private static func sparkTop(_ values: [Int]) -> Double {
        let top = Double(values.max() ?? 0)
        return max(1, top * (values.min() == values.max() ? 2 : 1.2))
    }

    private func figure(_ label: String, _ days: [DayFigures], _ value: KeyPath<DayFigures, Int>, note: String? = nil) -> some View {
        let today = days.last?[keyPath: value] ?? 0
        let before = days.dropLast().suffix(7).map { $0[keyPath: value] }
        let usual = before.isEmpty ? 0 : Int((Double(before.reduce(0, +)) / Double(before.count)).rounded())
        let against = usual == 0 ? "No usual yet" : today == usual ? "Same as usual"
            : "\(today > usual ? "Above" : "Below") the usual \(shortCount(usual))"
        return Card(padding: T.Spacing.l + 2) {
            VStack(alignment: .leading, spacing: T.Spacing.xs) {
                SectionTitle(text: label)
                HStack(alignment: .bottom, spacing: T.Spacing.m) {
                    Text(model.usage == nil ? "-" : shortCount(today)).dashText(T.Typography.figure).monospacedDigit()
                        .lineLimit(1).fixedSize()
                    Spacer(minLength: 0)
                    Chart(days, id: \.day) { d in
                        LineMark(x: .value("Day", d.day), y: .value(label, d[keyPath: value]))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(T.Colors.accent.color)
                    }
                    .chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden)
                    .chartYScale(domain: 0...Self.sparkTop(days.map { $0[keyPath: value] }))
                    .frame(maxWidth: 76).frame(height: 28)
                    // Nothing happened in 14 days: no line to draw.
                    .opacity(days.contains { $0[keyPath: value] > 0 } ? 1 : 0)
                    .accessibilityHidden(true)
                }
                Text(against).dashText(T.Typography.rowMeta, T.Colors.textTertiary).monospacedDigit().lineLimit(1)
                Text(note ?? " ").dashText(T.Typography.rowMeta, T.Colors.textTertiary).monospacedDigit().lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Chart

    /// The agents with usage to show, claude first.
    private var chartAgents: [String] {
        let used = Set(model.usage?.days.map(\.agent) ?? [])
        return ["claude", "codex", "omp", "pi"].filter { used.contains($0) }
    }

    private struct Bar: Identifiable {
        var day: Date, agent: String, tokens: Int
        var id: String { "\(day.timeIntervalSince1970) \(agent)" }
    }

    private var bars: [Bar] {
        guard let usage = model.usage else { return [] }
        let now = Date()
        return chartAgents.flatMap { agent in
            UsageReport(days: usage.days.filter { $0.agent == agent }).tokensByDay(last: 14, now: now)
                .map { Bar(day: $0.day, agent: agent, tokens: $0.tokens) }
        }
    }

    private var chart: some View {
        let bars = bars
        let shown = picked.map { p in bars.filter { Calendar.current.isDate($0.day, inSameDayAs: p) } } ?? []
        return Card {
            VStack(alignment: .leading, spacing: T.Spacing.l) {
                HStack(spacing: T.Spacing.l) {
                    SectionTitle(text: "Tokens per day")
                    Spacer(minLength: 0)
                    if let day = shown.first?.day {
                        Text(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                            .dashText(T.Typography.rowMeta, T.Colors.textSecondary)
                    }
                    ForEach(chartAgents, id: \.self) { agent in
                        HStack(spacing: T.Spacing.xs) {
                            RoundedRectangle(cornerRadius: 2).fill(AgentIdentity.color(agent).color).frame(width: 8, height: 8)
                            Text(AgentIdentity.name(agent) + (shown.first { $0.agent == agent }.map { " \(shortCount($0.tokens))" } ?? ""))
                                .dashText(T.Typography.rowMeta, T.Colors.textSecondary).monospacedDigit()
                        }
                    }
                }
                if model.usage == nil {
                    ProgressView("Reading transcripts...").controlSize(.small).frame(maxWidth: .infinity, minHeight: 170)
                } else if bars.allSatisfy({ $0.tokens == 0 }) {
                    Text("No usage in the last 14 days. Turns of Claude Code, Codex, omp and pi show here.")
                        .dashText(T.Typography.body, T.Colors.textSecondary).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 170)
                } else {
                    Chart(bars) {
                        BarMark(x: .value("Day", $0.day, unit: .day), y: .value("Tokens", $0.tokens), width: .ratio(0.62))
                            .foregroundStyle(by: .value("Agent", $0.agent))
                            .cornerRadius(2)
                            .opacity(picked == nil || Calendar.current.isDate($0.day, inSameDayAs: picked!) ? 1 : 0.4)
                    }
                    .chartForegroundStyleScale(domain: chartAgents, range: chartAgents.map { AgentIdentity.color($0).color })
                    .chartLegend(.hidden)
                    .chartXSelection(value: $picked)
                    .chartXAxis {
                        AxisMarks(values: .stride(by: .day, count: 3)) {
                            AxisValueLabel(format: .dateTime.month(.abbreviated).day(), centered: true)
                        }
                    }
                    .chartYAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { v in
                            AxisGridLine().foregroundStyle(T.Colors.separator.color)
                            AxisValueLabel { if let n = v.as(Int.self) { Text(shortCount(n)) } }
                        }
                    }
                    .frame(height: 220)
                }
            }
        }
    }

    @ViewBuilder private var models: some View {
        let rows = model.usage?.byModel(since: Date().addingTimeInterval(-13 * 86400)) ?? []
        if !rows.isEmpty {
            let top = max(rows.first?.tokens ?? 1, 1)
            Card {
                VStack(alignment: .leading, spacing: T.Spacing.l) {
                    SectionTitle(text: "Models, 14 days")
                    ForEach(rows.prefix(4), id: \.model) { row in
                        VStack(alignment: .leading, spacing: T.Spacing.xs) {
                            HStack {
                                Text(plainText(row.model)).dashText(T.Typography.rowSubtitle).lineLimit(1)
                                Spacer()
                                Text(shortCount(row.tokens)).dashText(T.Typography.rowMeta, T.Colors.textTertiary).monospacedDigit()
                            }
                            Meter(value: Double(row.tokens) / Double(top), color: T.Colors.textTertiary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    // MARK: Repos

    private var attention: some View {
        let rows = model.attention
        return Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(text: "Repos that need attention").padding(T.Spacing.xl).padding(.bottom, -T.Spacing.m)
                if rows.isEmpty {
                    VStack(alignment: .leading, spacing: T.Spacing.m) {
                        Text(model.state.roots.isEmpty ? "Add a folder to watch your repos."
                             : model.repos.isEmpty ? (model.scanning ? "Looking for repos..." : "No repos found yet.")
                             : "All \(model.repos.count) repos are in order.")
                            .dashText(T.Typography.body, T.Colors.textSecondary)
                        if model.repos.isEmpty, !model.scanning {
                            Button("Open Projects") { model.page = .projects }.buttonStyle(.dashSmall)
                        }
                    }
                    .padding(.horizontal, T.Spacing.xl).padding(.top, T.Spacing.xl).padding(.bottom, T.Spacing.l)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(Array(rows.prefix(6).enumerated()), id: \.element.repo.path) { i, row in
                        if i > 0 { Hairline().padding(.horizontal, T.Spacing.xl) }
                        AttentionRow(model: model, repo: row.repo, why: row.why)
                    }
                    if rows.count > 6 {
                        Button("\(rows.count - 6) more in Projects") { model.page = .projects; model.filter = .attention }
                            .buttonStyle(.plain).dashText(T.Typography.rowMeta, T.Colors.accent)
                            .padding(.horizontal, T.Spacing.xl).padding(.bottom, T.Spacing.l)
                    }
                }
            }
            .padding(.bottom, T.Spacing.xs)
        }
    }
}

/// A thin bar, 0 to 1.
struct Meter: View {
    let value: Double
    var color = BrattyTokens.Colors.textTertiary

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(T.Colors.controlHover.color)
                Capsule().fill(color.color).frame(width: max(3, g.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

private struct AgentCard: View {
    let model: DashboardModel
    let row: LiveRow
    let compact: Bool
    @State private var hovering = false

    var body: some View {
        let state = row.failed ? T.Colors.stateFailed : T.Colors.stateNeedsInput
        let loud = row.needsYou || row.failed
        Button { if let pane = row.paneID { model.goTo(pane: pane) } } label: {
            HStack(spacing: T.Spacing.l) {
                AgentMark(agent: row.agent, size: 30)
                VStack(alignment: .leading, spacing: T.Spacing.xs) {
                    HStack(spacing: T.Spacing.m) {
                        Text(plainText(row.project)).dashText(T.Typography.rowTitle).lineLimit(1).layoutPriority(1)
                        // The narrow card says it with its edge and its button.
                        if loud, !compact {
                            StatusPill(text: row.failed ? "Failed" : "Waiting for you",
                                       symbol: row.failed ? "xmark" : "questionmark", tone: row.failed ? .bad : .info)
                        }
                        if row.paneID == nil { StatusPill(text: "Outside Bratty") }
                    }
                    Text(row.doing).dashText(T.Typography.rowSubtitle, loud ? T.Colors.textPrimary : T.Colors.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: T.Spacing.m)
                if row.paneID != nil, hovering || loud {
                    Text("Go to").font(.system(size: 11, weight: .medium))
                        .foregroundStyle((loud ? T.Colors.onAccent : T.Colors.textPrimary).color)
                        .padding(.horizontal, 10).frame(height: 22)
                        .background((loud ? T.Colors.accent : T.Colors.controlHover).color, in: RoundedRectangle(cornerRadius: 5))
                }
                if let n = row.context, !compact {
                    // ponytail: the window size is not reported, so a 200k window is assumed until the count passes it.
                    let limit = n > 200_000 ? 1_000_000.0 : 200_000.0
                    VStack(alignment: .trailing, spacing: T.Spacing.xs) {
                        Text("\(shortCount(n)) context").dashText(T.Typography.rowMeta, T.Colors.textTertiary).monospacedDigit()
                        Meter(value: Double(n) / limit, color: Double(n) / limit > 0.75 ? DashColor.warning : T.Colors.textTertiary)
                    }
                    .frame(width: 84)
                    .help("\(n) tokens in the context window")
                }
                AgeText(date: row.since)
            }
            .padding(.horizontal, T.Spacing.l).padding(.vertical, T.Spacing.l)
            .hoverWash(hovering, radius: 10)
            .cardSurface(edge: loud ? state.opacity(0.7) : T.Colors.separator)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(DashMotion.quick) { hovering = h } }
        .accessibilityLabel("\(AgentIdentity.name(row.agent)) in \(row.project): \(row.doing)" + (row.paneID == nil ? "" : ". Go to"))
    }
}

private struct AttentionRow: View {
    let model: DashboardModel
    let repo: RepoStatus
    let why: String
    @State private var hovering = false

    var body: some View {
        HStack(spacing: T.Spacing.m) {
            Button { model.show(repo: repo.path) } label: {
                VStack(alignment: .leading, spacing: T.Spacing.xxs) {
                    Text(plainText(repo.name)).dashText(T.Typography.rowTitle).lineLimit(1)
                    Text(model.failures[repo.path].map { plainText($0) } ?? why)
                        .dashText(T.Typography.rowMeta, model.failures[repo.path] == nil ? T.Colors.textSecondary : T.Colors.stateFailed)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            action
        }
        .padding(.horizontal, T.Spacing.xl).padding(.vertical, T.Spacing.m)
        .background(hovering ? T.Colors.rowHover.color : .clear)
        .onHover { hovering = $0 }
    }

    @ViewBuilder private var action: some View {
        if model.busy.contains(repo.path) {
            ProgressView().controlSize(.small).accessibilityLabel("Working")
        } else if repo.error == nil, repo.conflicts == 0, repo.behind > 0, repo.ahead == 0 {
            Button("Pull") { Task { await model.run(.pull, on: [repo.path]) } }.buttonStyle(.dashSmall)
        } else if repo.error == nil, repo.conflicts == 0, repo.ahead > 0, repo.behind == 0 {
            Button("Push...") { model.pushConfirm = [repo.path] }.buttonStyle(.dashSmall)
        } else {
            Button(repo.changeCount > 0 ? "Review changes" : "Open") { model.show(repo: repo.path) }.buttonStyle(.dashSmall)
        }
    }
}
