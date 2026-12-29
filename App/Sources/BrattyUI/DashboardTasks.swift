import BrattyInspect
import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

/// The to-do lists the open agents keep, as they work through them.
struct DashboardTasks: View {
    @Bindable var model: DashboardModel

    var body: some View {
        // Working agents first; within that, the ones with a list.
        let rows = model.live.sorted { rank($0) < rank($1) }
        let shown = rows.filter { model.taskRepo.isEmpty || $0.project == model.taskRepo }
        let projects = Set(rows.map(\.project)).union(model.taskRepo.isEmpty ? [] : [model.taskRepo]).sorted()
        VStack(spacing: 0) {
            PageHeader(title: "Tasks", subtitle: rows.isEmpty ? nil : summary(rows)) {
                if projects.count > 1 {
                    Picker("Project", selection: $model.taskRepo) {
                        Text("All projects").tag("")
                        ForEach(projects, id: \.self) { Text(plainText($0)).tag($0) }
                    }.labelsHidden().frame(maxWidth: 220, alignment: .trailing)
                }
            }
            if shown.isEmpty {
                EmptyState(symbol: "checklist", title: "No agent is active",
                           text: "The to-do list of every open agent shows here while it works. Your own tasks are on the Board page of the right sidebar.") {
                    Button("Start one from Projects") { model.page = .projects }.buttonStyle(.dashPrimary)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 360), spacing: T.Spacing.xl, alignment: .top)],
                              alignment: .leading, spacing: T.Spacing.xl) {
                        ForEach(shown) { AgentTasksCard(model: model, row: $0) }
                    }
                    .padding(.horizontal, T.Spacing.xxl).padding(.bottom, T.Spacing.xxl)
                }
            }
        }
    }

    private func rank(_ row: LiveRow) -> Int {
        let state = switch row.state {
        case .needsYou, .failed: 0
        case .working: 2
        case .done, .idle: 4
        }
        return state + (row.todos.isEmpty ? 1 : 0)
    }

    private func summary(_ rows: [LiveRow]) -> String {
        let open = model.activeTaskCount
        return "\(rows.count) \(rows.count == 1 ? "agent" : "agents"), \(open) open \(open == 1 ? "task" : "tasks")"
    }
}

private struct AgentTasksCard: View {
    let model: DashboardModel
    let row: LiveRow
    @State private var showDone = false

    var body: some View {
        let done = row.todos.count { $0.isDone }
        Card(edge: row.needsYou ? T.Colors.stateNeedsInput.opacity(0.7) : row.failed ? T.Colors.stateFailed.opacity(0.7) : T.Colors.separator) {
            VStack(alignment: .leading, spacing: T.Spacing.l) {
                header
                if row.todos.isEmpty {
                    Text(row.doing).dashText(T.Typography.body, T.Colors.textSecondary).lineLimit(3)
                    Text("This agent keeps no to-do list.").dashText(T.Typography.rowMeta, T.Colors.textTertiary)
                } else {
                    VStack(alignment: .leading, spacing: T.Spacing.s) {
                        HStack {
                            Text("\(done) of \(row.todos.count) done").dashText(T.Typography.rowMeta, T.Colors.textSecondary).monospacedDigit()
                            Spacer(minLength: T.Spacing.m)
                            if done > 0 {
                                Button(showDone ? "Hide done" : "Show done") { showDone.toggle() }
                                    .buttonStyle(.plain).dashText(T.Typography.rowMeta, T.Colors.accent)
                            }
                        }
                        Meter(value: Double(done) / Double(row.todos.count), color: DashColor.added)
                    }
                    list
                }
                if !row.side.isEmpty {
                    Hairline()
                    ForEach(row.side) { side in
                        HStack(spacing: T.Spacing.m) {
                            Image(systemName: side.kind == .subagent ? "person.2" : "terminal").font(.system(size: 10))
                                .foregroundStyle(T.Colors.textTertiary.color).frame(width: 16)
                                .accessibilityLabel(side.kind == .subagent ? "Subagent" : "Background command")
                            Text(plainText(side.title)).dashText(T.Typography.rowSubtitle, T.Colors.textSecondary).lineLimit(1)
                            Spacer(minLength: T.Spacing.m)
                            AgeText(date: side.since)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        HStack(spacing: T.Spacing.l) {
            AgentMark(agent: row.agent, size: 26)
            VStack(alignment: .leading, spacing: T.Spacing.xxs) {
                Text(plainText(row.project)).dashText(T.Typography.rowTitle).lineLimit(1)
                if !row.title.isEmpty { Text(row.title).dashText(T.Typography.rowMeta, T.Colors.textTertiary).lineLimit(1) }
            }
            Spacer(minLength: T.Spacing.m)
            LiveStatePill(state: row.state)
            if let pane = row.paneID {
                Button("Go to") { model.goTo(pane: pane) }.buttonStyle(.dashSmall)
            } else {
                StatusPill(text: "Outside Bratty")
            }
        }
    }

    private var list: some View {
        let items = row.todos.filter { showDone || !$0.isDone }
        return VStack(alignment: .leading, spacing: T.Spacing.m) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, todo in
                if let phase = todo.phase, i == 0 || items[i - 1].phase != phase {
                    SectionTitle(text: plainText(phase)).padding(.top, i == 0 ? 0 : T.Spacing.s)
                }
                item(todo)
            }
            if items.isEmpty { Text("Every task is done.").dashText(T.Typography.body, T.Colors.textSecondary) }
        }
    }

    private func item(_ todo: InspectTodo) -> some View {
        let current = todo.status == "in_progress"
        return HStack(alignment: .firstTextBaseline, spacing: T.Spacing.m) {
            Image(systemName: todo.isDone ? "checkmark.circle.fill" : current ? "circle.dotted.circle" : "circle")
                .font(.system(size: 12, weight: current ? .semibold : .regular))
                .foregroundStyle((todo.isDone ? DashColor.added : current ? T.Colors.accent : T.Colors.textTertiary).color)
                .accessibilityLabel(todo.isDone ? "Done" : current ? "In progress" : "To do")
            Text(plainText(todo.text))
                .dashText(current ? T.Typography.rowTitle : T.Typography.rowSubtitle,
                          current ? T.Colors.textPrimary : todo.isDone ? T.Colors.textTertiary : T.Colors.textSecondary)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
    }
}
