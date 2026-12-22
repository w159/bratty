import BrattyProjects
import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

struct DashboardTasks: View {
    @Bindable var model: DashboardModel
    @State private var draft = ""
    @State private var draftRepo = ""
    @State private var dropTarget: ProjectTask.State?
    @State private var editing: UUID?
    @State private var editText = ""
    @State private var needsRepo: UUID?

    private var repoPaths: [String] { model.repos.keys.sorted { name($0) < name($1) } }
    private func name(_ path: String) -> String { plainText((path as NSString).lastPathComponent) }

    var body: some View {
        let open = model.state.tasks.count { $0.state != .done }
        VStack(spacing: 0) {
            PageHeader(title: "Tasks", subtitle: model.state.tasks.isEmpty ? "Write it down, then hand it to an agent."
                       : "\(open) open") {
                Picker("Show", selection: $model.taskRepo) {
                    Text("All repos").tag("")
                    ForEach(repoPaths, id: \.self) { Text(name($0)).tag($0) }
                }.labelsHidden().frame(maxWidth: 220, alignment: .trailing)
            }
            quickAdd.padding(.horizontal, T.Spacing.xxl).padding(.bottom, T.Spacing.xl)
            HStack(alignment: .top, spacing: T.Spacing.l) {
                column("To do", .todo)
                column("Doing", .doing)
                column("Done", .done)
            }
            .padding(.horizontal, T.Spacing.xxl).padding(.bottom, T.Spacing.xxl)
        }
    }

    /// The repo a new task gets: the one picked in the field, or the one the page shows.
    private var target: String { model.taskRepo.isEmpty ? draftRepo : model.taskRepo }

    private var quickAdd: some View {
        HStack(spacing: T.Spacing.m) {
            Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(T.Colors.textTertiary.color).accessibilityHidden(true)
            TextField("Add a task and press Return", text: $draft)
                .textFieldStyle(.plain).font(T.Typography.historyTitle.font).onSubmit(add)
                .accessibilityLabel("New task")
            Menu {
                Button("No repo") { draftRepo = ""; model.taskRepo = "" }
                ForEach(repoPaths, id: \.self) { p in
                    Button(name(p)) { draftRepo = p; if !model.taskRepo.isEmpty { model.taskRepo = p } }
                }
            } label: { Label(target.isEmpty ? "No repo" : name(target), systemImage: "folder") }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Repo of the new task")
            Button("Add", action: add).buttonStyle(.dashSmallPrimary)
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.leading, T.Spacing.l).padding(.trailing, T.Spacing.m).frame(height: 38)
        .cardSurface(edge: T.Colors.border, radius: 9)
    }

    private func add() {
        model.addTask(draft, repo: target.isEmpty ? nil : target)
        draft = ""
    }

    private func column(_ title: String, _ state: ProjectTask.State) -> some View {
        let tasks = model.state.tasks.filter { $0.state == state && (model.taskRepo.isEmpty || $0.repo == model.taskRepo) }
        return VStack(alignment: .leading, spacing: T.Spacing.m) {
            HStack(spacing: T.Spacing.s) {
                Circle().fill((state == .todo ? T.Colors.textTertiary : state == .doing ? DashColor.link : DashColor.added).color)
                    .frame(width: 7, height: 7).accessibilityHidden(true)
                SectionTitle(text: title)
                Text("\(tasks.count)").dashText(T.Typography.rowMeta, T.Colors.textTertiary).monospacedDigit()
            }
            .padding(.horizontal, T.Spacing.s).padding(.top, T.Spacing.s)
            ScrollView {
                VStack(spacing: T.Spacing.m) {
                    ForEach(tasks) { card($0) }
                    if tasks.isEmpty { placeholder(state) }
                }
            }
        }
        .padding(T.Spacing.m)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(dropTarget == state ? T.Colors.rowSelected.color : T.Colors.rowHover.color,
                    in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { ids, _ in
            let found = ids.compactMap(UUID.init)
            found.forEach { model.move($0, to: state) }
            return !found.isEmpty
        } isTargeted: { dropTarget = $0 ? state : dropTarget == state ? nil : dropTarget }
    }

    private func placeholder(_ state: ProjectTask.State) -> some View {
        let (symbol, text) = switch state {
        case .todo: ("tray", "Nothing waiting. Add a task above.")
        case .doing: ("sparkles", "Hand a task to an agent, or drag one here.")
        case .done: ("checkmark.circle", "Finished tasks land here.")
        }
        return VStack(spacing: T.Spacing.m) {
            Image(systemName: symbol).font(.system(size: 18, weight: .light)).accessibilityHidden(true)
            Text(text).font(T.Typography.rowSubtitle.font).multilineTextAlignment(.center)
        }
        .foregroundStyle(T.Colors.textTertiary.color)
        .frame(maxWidth: .infinity).padding(.horizontal, T.Spacing.l).padding(.vertical, T.Spacing.xxxl)
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(T.Colors.border.color, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
    }

    private func handOver(_ t: ProjectTask, _ agent: String) {
        if !model.handOver(t.id, to: agent), t.repo == nil { needsRepo = t.id }
    }

    private func card(_ t: ProjectTask) -> some View {
        let pane = t.state == .doing ? model.live.first { $0.id == t.session } : nil
        return VStack(alignment: .leading, spacing: T.Spacing.m) {
            HStack(alignment: .top, spacing: T.Spacing.m) {
                if let pane { AgentMark(agent: pane.agent, size: 20) }
                if editing == t.id {
                    TextField("Task", text: $editText, axis: .vertical).textFieldStyle(.roundedBorder)
                        .onSubmit {
                            let text = editText.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !text.isEmpty { model.update(t.id) { $0.title = text } }
                            editing = nil
                        }
                        .onExitCommand { editing = nil }
                } else {
                    Text(plainText(t.title, lines: true))
                        .dashText(T.Typography.rowTitle, t.state == .done ? T.Colors.textSecondary : T.Colors.textPrimary)
                        .lineLimit(4).frame(maxWidth: .infinity, alignment: .leading)
                }
                menu(t)
            }
            if let pane {
                Button { model.goTo(pane: pane.id) } label: {
                    StatusPill(text: pane.needsYou ? "Needs input" : pane.failed ? "Failed" : "Working: \(pane.doing.prefix(28))",
                               tone: pane.needsYou ? .info : pane.failed ? .bad : .good)
                }
                .buttonStyle(.plain).help("Go to")
            }
            if needsRepo == t.id {
                Menu("Choose a repo first") {
                    ForEach(repoPaths, id: \.self) { p in
                        Button(name(p)) { model.update(t.id) { $0.repo = p }; needsRepo = nil }
                    }
                }.disabled(repoPaths.isEmpty)
                if repoPaths.isEmpty { Button("Add a folder in Projects") { model.page = .projects }.buttonStyle(.dashSmall) }
            }
            // The button has its own line: a narrow column would cut the repo's name.
            HStack(spacing: T.Spacing.s) {
                Image(systemName: "folder").font(.system(size: 10))
                    .foregroundStyle(T.Colors.textTertiary.color).accessibilityHidden(true)
                Text(t.repo.map(name) ?? "No repo").dashText(T.Typography.rowMeta, T.Colors.textTertiary).lineLimit(1)
                Spacer(minLength: T.Spacing.m)
                if t.state == .done, let at = t.finishedAt { AgeText(date: at) }
            }
            if t.state == .todo {
                Menu {
                    ForEach(model.agents, id: \.self) { a in Button(AgentIdentity.name(a)) { handOver(t, a) } }
                } label: { Label("Hand to agent", systemImage: "paperplane") }
                    .menuStyle(.button).buttonStyle(.dashSmall).fixedSize()
            }
        }
        .padding(T.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(radius: 10)
        .draggable(t.id.uuidString)
        .onTapGesture(count: 2) { edit(t) }
    }

    private func menu(_ t: ProjectTask) -> some View {
        Menu {
            Menu("Hand to agent") {
                ForEach(model.agents, id: \.self) { a in Button(AgentIdentity.name(a)) { handOver(t, a) } }
            }
            ForEach(ProjectTask.State.allCases, id: \.self) { s in
                if s != t.state {
                    Button("Move to \(s == .todo ? "To do" : s == .doing ? "Doing" : "Done")") { model.move(t.id, to: s) }
                }
            }
            Menu("Repo") {
                ForEach(repoPaths, id: \.self) { p in Button(name(p)) { model.update(t.id) { $0.repo = p } } }
            }
            Button("Edit") { edit(t) }
            Divider()
            Button("Delete Task", role: .destructive) { model.deleteTask(t.id) }
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Task actions")
    }

    private func edit(_ t: ProjectTask) { editText = t.title; editing = t.id }
}
