import BrattySessions
import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

struct DashboardActivity: View {
    @Bindable var model: DashboardModel
    @FocusState private var searching: Bool
    @State private var hovered: String?

    private func repoName(_ s: SessionRecord) -> String { s.cwd.map { ($0 as NSString).lastPathComponent } ?? "" }

    private var shown: [SessionRecord] {
        model.sessions.filter { s in
            (model.activityAgent.isEmpty || s.agent.rawValue == model.activityAgent)
                && (model.activityRepo.isEmpty || repoName(s) == model.activityRepo)
                && (model.activityQuery.isEmpty || "\(HistoryModel.title(s)) \(repoName(s)) \(s.gitBranch ?? "")"
                    .localizedCaseInsensitiveContains(model.activityQuery))
        }
        .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
    }

    var body: some View {
        let shown = shown
        VStack(spacing: 0) {
            PageHeader(title: "Activity", subtitle: model.sessions.isEmpty ? nil
                       : "\(shown.count) of \(model.sessions.count) sessions") {
                if model.controller?.history.indexing == true { ProgressView().controlSize(.small).accessibilityLabel("Indexing") }
            }
            HStack(spacing: T.Spacing.m) {
                SearchField(text: $model.activityQuery, prompt: "Search sessions", focus: $searching)
                    .frame(maxWidth: 300)
                Spacer(minLength: 0)
                Picker("Agent", selection: $model.activityAgent) {
                    Text("All agents").tag("")
                    ForEach(Array(Set(model.sessions.map(\.agent.rawValue))).sorted(), id: \.self) {
                        Text(AgentIdentity.name($0)).tag($0)
                    }
                }.labelsHidden().fixedSize()
                Picker("Repo", selection: $model.activityRepo) {
                    Text("All repos").tag("")
                    ForEach(Array(Set(model.sessions.map(repoName))).filter { !$0.isEmpty }.sorted(), id: \.self) {
                        Text(plainText($0)).tag($0)
                    }
                }.labelsHidden().frame(maxWidth: 200, alignment: .trailing)
            }
            .padding(.horizontal, T.Spacing.xxl).padding(.bottom, T.Spacing.l)
            Hairline()
            if let e = model.controller?.history.lastError {
                Text(plainText(e)).dashText(T.Typography.body, T.Colors.stateFailed).padding(T.Spacing.m)
            }
            if model.sessions.isEmpty, model.live.isEmpty {
                if model.controller?.history.indexing == true {
                    ProgressView("Reading sessions...").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    EmptyState(symbol: "clock", title: "No sessions yet",
                               text: "Sessions of your agents show here after their first turn.") {
                        Button("Start from Projects") { model.page = .projects }.buttonStyle(.dashPrimary)
                    }
                }
            } else if shown.isEmpty, !model.sessions.isEmpty {
                EmptyState(symbol: "magnifyingglass", title: "Nothing matches", text: "No session matches these filters.") {
                    Button("Clear Filters") { model.activityQuery = ""; model.activityAgent = ""; model.activityRepo = "" }
                        .buttonStyle(.dashQuiet)
                }
            } else {
                list(shown)
            }
        }
    }

    private func dayName(_ day: Date) -> String {
        Calendar.current.isDateInToday(day) ? "Today" : Calendar.current.isDateInYesterday(day) ? "Yesterday"
            : day.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    private func list(_ shown: [SessionRecord]) -> some View {
        let open = model.openSessions
        let days = Dictionary(grouping: shown.prefix(500)) { Calendar.current.startOfDay(for: $0.updatedAt ?? .distantPast) }
            .sorted { $0.key > $1.key }
        let filtering = !model.activityQuery.isEmpty || !model.activityAgent.isEmpty || !model.activityRepo.isEmpty
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !model.live.isEmpty, !filtering {
                    SectionTitle(text: "Live now").padding(.top, T.Spacing.xl).padding(.bottom, T.Spacing.s)
                    VStack(spacing: 0) {
                        ForEach(Array(model.live.enumerated()), id: \.element.id) { i, l in
                            if i > 0 { Hairline() }
                            liveRow(l)
                        }
                    }
                    .padding(.horizontal, T.Spacing.s).cardSurface()
                }
                ForEach(days, id: \.key) { day in
                    SectionTitle(text: dayName(day.key)).padding(.top, T.Spacing.xl).padding(.bottom, T.Spacing.s)
                    ForEach(Array(day.value.enumerated()), id: \.element.id) { i, s in
                        if i > 0 { Hairline().padding(.horizontal, T.Spacing.m) }
                        row(s, open: open.contains(s.id))
                    }
                }
            }
            .padding(.horizontal, T.Spacing.xxl).padding(.bottom, T.Spacing.xxl)
        }
    }

    private func liveRow(_ l: LiveRow) -> some View {
        Button { model.goTo(pane: l.id) } label: {
            HStack(spacing: T.Spacing.l) {
                AgentMark(agent: l.agent, size: 22)
                Text(plainText(l.project)).dashText(T.Typography.rowTitle).lineLimit(1)
                Text(l.doing).dashText(T.Typography.rowSubtitle, T.Colors.textSecondary).lineLimit(1)
                Spacer(minLength: T.Spacing.m)
                StatusPill(text: l.failed ? "Failed" : l.needsYou ? "Waiting for you" : "Working",
                           tone: l.failed ? .bad : l.needsYou ? .info : .good)
                AgeText(date: l.since)
            }
            .padding(.horizontal, T.Spacing.s).padding(.vertical, T.Spacing.m)
            .hoverWash(hovered == l.id)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? l.id : hovered == l.id ? nil : hovered }
        .help("Go to")
    }

    /// A button: Tab reaches it, Return and Space open it.
    private func row(_ s: SessionRecord, open: Bool) -> some View {
        Button { model.resume(s.id) } label: {
            HStack(spacing: T.Spacing.l) {
                AgentMark(agent: s.agent.rawValue, size: 22)
                Text(plainText(HistoryModel.title(s))).dashText(T.Typography.rowTitle).lineLimit(1)
                if open { StatusPill(text: "Open now", tone: .accent) }
                Spacer(minLength: T.Spacing.m)
                Text(plainText(repoName(s))).dashText(T.Typography.rowSubtitle, T.Colors.textSecondary).lineLimit(1)
                    .frame(width: 120, alignment: .leading)
                HStack(spacing: T.Spacing.xs) {
                    if let b = s.gitBranch, !b.isEmpty {
                        Image(systemName: "arrow.triangle.branch").font(.system(size: 10))
                            .foregroundStyle(T.Colors.textTertiary.color).accessibilityHidden(true)
                        Text(plainText(b)).dashText(T.Typography.rowSubtitle, T.Colors.textTertiary).lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(width: 140, alignment: .leading)
                Text("\(s.turnCount) turns").dashText(T.Typography.rowMeta, T.Colors.textTertiary).monospacedDigit()
                    .frame(width: 56, alignment: .trailing)
                Text(s.updatedAt?.formatted(date: .omitted, time: .shortened) ?? "")
                    .dashText(T.Typography.rowMeta, T.Colors.textTertiary).monospacedDigit()
                    .frame(width: 60, alignment: .trailing)
                    .help(s.updatedAt?.formatted(date: .abbreviated, time: .shortened) ?? "")
            }
            .padding(.horizontal, T.Spacing.m).padding(.vertical, T.Spacing.m)
            .hoverWash(hovered == s.id)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? s.id : hovered == s.id ? nil : hovered }
        .help("Resume")
    }
}
