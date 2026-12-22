import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

public enum SessionInfoTab: String, CaseIterable, Sendable {
    case overview, trace, prompt, context, tasks, data
    var title: String { rawValue.capitalized }
}

public struct SessionInfoView: View {
    let model: InspectorModel
    @State var tab: SessionInfoTab

    public init(model: InspectorModel, tab: SessionInfoTab = .overview) {
        self.model = model
        _tab = State(initialValue: tab)
    }

    public var body: some View {
        VStack(spacing: 0) {
            InspectorTabs(selection: $tab, title: \.title)
            Divider().overlay(T.Colors.border.color)
            HStack(spacing: T.Spacing.m) {
                if model.info.conversations.count > 0 { picker }
                Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain)
                    .foregroundStyle(T.Colors.textPrimary.color)
                    .help("Refresh")
                    .accessibilityLabel("Refresh")
                Spacer()
            }
            .padding(.horizontal, T.Spacing.l)
            .padding(.vertical, T.Spacing.s)
            Divider().overlay(T.Colors.border.color)
            if model.state != .ready {
                InspectorStateView(state: model.state)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: T.Spacing.m) {
                        switch tab {
                        case .overview: SessionOverview(info: model.info)
                        case .trace: SessionTrace(info: model.info)
                        case .prompt: SessionPrompt(info: model.info)
                        case .context: SessionContext(info: model.info)
                        case .tasks: SessionTasks(info: model.info)
                        case .data: SessionData(info: model.info, load: model.entryJSON)
                        }
                    }
                    .padding(T.Spacing.l)
                }
                .id(tab)
            }
        }
    }

    private var picker: some View {
        let all = model.info.conversations
        let current = all.first { $0.id == model.conversation } ?? all.first
        return Menu {
            ForEach(all) { c in
                Button(c.name) {
                    model.conversation = c.id
                    model.reload()
                }
            }
        } label: {
            Text(current?.name ?? "Main")
        }
        .fixedSize()
        .accessibilityLabel("Conversation")
    }
}

private func date(_ d: Date?) -> String { d?.formatted(date: .abbreviated, time: .standard) ?? "" }
private func dollars(_ d: Double?) -> String { d.map { String(format: "$%.4f", $0) } ?? "-" }

struct SessionOverview: View {
    let info: SessionInfo
    var body: some View {
        InspectorTitle(title: "Session")
        InspectorKeyValues(rows: [
            InspectorPair(key: "Agent", value: info.agent),
            InspectorPair(key: "Session id", value: info.sessionID, mono: true),
            InspectorPair(key: "Model", value: info.model),
            InspectorPair(key: "Model provider", value: info.provider),
            InspectorPair(key: "Location", value: info.location, mono: true),
            InspectorPair(key: "Branch", value: info.branch, mono: true),
            InspectorPair(key: "Started", value: date(info.started)),
        ].filter { !$0.value.isEmpty })
        if !info.conversations.isEmpty {
            InspectorTable(columns: ["Conversation", "Model", "Run", "Last activity"],
                           rows: info.conversations.map { [$0.name, $0.model, $0.state, date($0.lastActivity)] },
                           trailingFrom: 3)
        }

        InspectorTitle(title: "Storage")
        if info.folder.isEmpty {
            InspectorNote("This agent does not record where the session is stored.")
        } else {
            InspectorNote("Where the agent writes this session's conversations.")
            InspectorKeyValues(rows: [InspectorPair(key: "Folder", value: info.folder, mono: true)])
            InspectorTable(columns: ["File", "Size"], rows: info.files.map { [$0.name, InspectorFormat.bytes($0.bytes)] },
                           trailingFrom: 1)
        }

        InspectorTitle(title: "Activity")
        InspectorStats(stats: [
            InspectorStat(label: "Run", value: info.conversations.first?.state ?? "-"),
            InspectorStat(label: "Live tasks", value: "\(info.liveTasks.count)"),
            InspectorStat(label: "Subagents", value: "\(info.subagents.count)"),
            InspectorStat(label: "Shells", value: "\(info.shells.count)"),
        ])

        InspectorTitle(title: "Usage")
        if info.usage.isEmpty {
            InspectorNote("This agent does not record token usage.")
        } else {
            InspectorNote("Every conversation's model calls.")
            // The table when the panel is wide enough for six columns, else one card per model.
            ViewThatFits(in: .horizontal) {
                InspectorTable(columns: ["Model", "Input", "Output", "Cache read", "Cache write", "Cost"],
                               rows: info.usage.map {
                                   [$0.model, InspectorFormat.compact($0.input), InspectorFormat.compact($0.output),
                                    InspectorFormat.compact($0.cacheRead), InspectorFormat.compact($0.cacheWrite), dollars($0.cost)]
                               }, trailingFrom: 1)
                    .frame(minWidth: 470)
                VStack(alignment: .leading, spacing: T.Spacing.m) {
                    ForEach(info.usage, id: \.model) { u in
                        Text(u.model).font(.system(size: T.Typography.body.size, design: .monospaced))
                            .foregroundStyle(T.Colors.textPrimary.color)
                        InspectorStats(stats: [
                            InspectorStat(label: "Input", value: InspectorFormat.compact(u.input)),
                            InspectorStat(label: "Output", value: InspectorFormat.compact(u.output)),
                            InspectorStat(label: "Cache read", value: InspectorFormat.compact(u.cacheRead)),
                            InspectorStat(label: "Cache write", value: InspectorFormat.compact(u.cacheWrite)),
                            InspectorStat(label: "Cost", value: dollars(u.cost)),
                        ])
                    }
                }
            }
        }

        InspectorTitle(title: "Agent process")
        if info.processes.isEmpty {
            InspectorNote("The agent is not running in this pane.")
        } else {
            ForEach(info.processes, id: \.pid) { p in
                InspectorStats(stats: [
                    InspectorStat(label: "Process id", value: "\(p.pid)"),
                    InspectorStat(label: "Version", value: info.version.isEmpty ? p.name : info.version),
                    InspectorStat(label: "Up for", value: InspectorFormat.duration(p.uptime.rounded())),
                    InspectorStat(label: "Memory (RSS)", value: InspectorFormat.bytes(p.memory)),
                    InspectorStat(label: "CPU", value: String(format: "%.0f%%", p.cpu)),
                ])
            }
        }
    }
}

struct SessionTrace: View {
    let info: SessionInfo
    var body: some View {
        let spans = info.runs.flatMap(\.spans)
        let input = info.usage.reduce(0) { $0 + $1.input + $1.cacheRead + $1.cacheWrite }
        let cached = info.usage.reduce(0) { $0 + $1.cacheRead }
        let costs = info.usage.compactMap(\.cost)
        InspectorStats(stats: [
            InspectorStat(label: "Runs", value: "\(info.runs.count)"),
            InspectorStat(label: "Model calls", value: "\(spans.filter(\.isModel).count)"),
            InspectorStat(label: "Tool calls", value: "\(spans.filter { !$0.isModel }.count)"),
            InspectorStat(label: "Errors", value: "\(info.errors)"),
            InspectorStat(label: "Input", value: info.usage.isEmpty ? "-" : InspectorFormat.compact(input)),
            InspectorStat(label: "Output", value: info.usage.isEmpty ? "-" : InspectorFormat.compact(info.usage.reduce(0) { $0 + $1.output })),
            InspectorStat(label: "Cache hit", value: input == 0 ? "-" : "\(cached * 100 / input)%"),
            InspectorStat(label: "Cost", value: dollars(costs.isEmpty ? nil : costs.reduce(0, +))),
        ])

        InspectorTitle(title: "Context per request")
        if info.requests.isEmpty {
            InspectorNote("This agent does not record the size of each request.")
        } else {
            InspectorNote("Input tokens of each model call; the solid part was read from the provider's cache.")
            ContextBars(requests: info.requests)
        }

        InspectorTitle(title: "Runs")
        if info.runs.isEmpty { InspectorNote("No runs yet.") }
        ForEach(info.runs) { run in
            InspectorDisclosure(title: run.prompt, trailing: run.summary, mono: false,
                                initiallyOpen: run.id == info.runs.last?.id) {
                Waterfall(spans: run.spans)
            }
        }
    }
}

/// One bar per request, drawn in a single canvas so thousands stay cheap.
struct ContextBars: View {
    let requests: [SessionInfo.Request]
    var body: some View {
        Canvas { g, size in
            let top = Double(max(requests.map(\.input).max() ?? 1, 1))
            let w = size.width / Double(requests.count)
            for (i, r) in requests.enumerated() {
                let x = Double(i) * w
                for (value, alpha) in [(r.input, 0.35), (r.cached, 1.0)] {
                    let h = size.height * Double(value) / top
                    g.fill(Path(CGRect(x: x, y: size.height - h, width: max(w - 1, 0.5), height: h)),
                           with: .color(inspectorSwatch(0).opacity(alpha)))
                }
            }
        }
        .frame(height: 110)
        .overlay(alignment: .bottom) { Rectangle().fill(T.Colors.border.color).frame(height: 1) }
        .accessibilityLabel("Context per request, \(requests.count) requests, last \(requests.last?.input ?? 0) tokens")
    }
}

struct Waterfall: View {
    let spans: [SessionInfo.Span]
    var body: some View {
        let total = max(spans.map { $0.start + $0.duration }.max() ?? 1, 0.001)
        LazyVStack(spacing: T.Spacing.xs) {
            ForEach(spans) { span in
                let color = inspectorSwatch(span.isModel ? 0 : 3)
                HStack(spacing: T.Spacing.m) {
                    HStack(spacing: T.Spacing.xs) {
                        Circle().fill(color).frame(width: 6, height: 6)
                        Text(span.name).lineLimit(1).truncationMode(.tail)
                    }
                    .padding(.leading, CGFloat(span.depth) * T.Spacing.l)
                    .frame(width: 130, alignment: .leading)
                    GeometryReader { geo in
                        let w = max(geo.size.width * span.duration / total, 2)
                        RoundedRectangle(cornerRadius: 2).fill(color)
                            .frame(width: w, height: geo.size.height)
                            .offset(x: min(geo.size.width * span.start / total, geo.size.width - w))
                    }
                    .frame(height: 12)
                    Text(InspectorFormat.duration(span.duration))
                        .monospacedDigit().foregroundStyle(T.Colors.textSecondary.color)
                        .frame(width: 52, alignment: .trailing)
                }
                .font(T.Typography.body.font)
                .foregroundStyle(T.Colors.textPrimary.color)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
