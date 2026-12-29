import AppKit
import BrattyInspect
import BrattyProjects
import BrattyTokens
import BrattyWorkspace
import SwiftUI

private typealias T = BrattyTokens

/// An agent session in this project whose own to-do list belongs on the board.
struct BoardSession: Equatable, Sendable {
    var id: String
    var name: String
    var transcript: String
    var agent: String
}

struct BoardGroup: Identifiable, Equatable {
    var id: String
    var title: String
    var items: [BoardItem]
}

@MainActor @Observable final class BoardModel {
    enum Phase: Equatable { case loading, noFolder, ssh(String), ready, failed(String) }

    var phase = Phase.loading
    private(set) var folder: String?
    private(set) var items: [BoardItem] = []
    private(set) var names: [String: String] = [:]
    var filter = ""
    var draft = ""
    /// Where a new item goes.
    var target = BoardTarget.tasks
    var editing: BoardItem.Source?
    var editText = ""
    var error: String?
    /// Plan files that exist here, offered as targets.
    private(set) var files: [String] = []
    private(set) var agents: [String] = []
    /// Asked at every reload: the sessions open in this project.
    @ObservationIgnored var sessions: () -> [BoardSession] = { [] }
    /// The store changed under the dashboard's feet.
    @ObservationIgnored var saved: () -> Void = {}
    @ObservationIgnored var handOver: (BoardItem, String) -> Void = { _, _ in }
    let store: ProjectStore
    private var readers: [String: SessionInspector] = [:]
    private var generation = 0

    init(store: ProjectStore, agents: [String] = []) {
        self.store = store
        self.agents = agents
    }

    private var board: ProjectBoard? {
        folder.map { ProjectBoard(folder: URL(fileURLWithPath: $0), store: store) }
    }

    func show(directory: String?, ssh: String?) {
        let top = ssh == nil ? directory.map { repositoryTop($0) ?? $0 } : nil
        if top != folder || ssh != nil {
            generation += 1
            folder = top
            (items, filter, draft, target, editing, error) = ([], "", "", .tasks, nil, nil)
            phase = ssh.map { .ssh($0) } ?? (top == nil ? .noFolder : .loading)
        }
    }

    func reload() async {
        guard let board, let folder else { return }
        generation += 1
        let mine = generation
        var todos: [AgentTodo] = [], names: [String: String] = [:]
        for session in sessions() {
            let reader = readers[session.transcript] ?? SessionInspector(
                file: URL(fileURLWithPath: session.transcript), agent: InspectAgent(rawValue: session.agent) ?? .claude)
            readers[session.transcript] = reader
            names[session.id] = session.name
            for (i, todo) in await reader.refresh().tasks.todos.enumerated() {
                let state: ProjectTask.State = switch todo.status {
                case "completed": .done
                case "in_progress": .doing
                default: .todo
                }
                todos.append(AgentTodo(title: todo.text, state: state, session: session.id, index: i))
            }
        }
        guard mine == generation else { return }
        do {
            let items = try board.load(agent: todos)
            if items != self.items { self.items = items }
            self.names = names
            files = ProjectBoard.files.filter { FileManager.default.fileExists(atPath: folder + "/" + $0) }
            if phase != .ready { phase = .ready }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Grouped by where each came from: your tasks, each session, each file.
    var groups: [BoardGroup] {
        let needle = filter.trimmingCharacters(in: .whitespaces)
        var out: [BoardGroup] = []
        for item in items where needle.isEmpty || item.title.localizedCaseInsensitiveContains(needle) {
            let (id, title) = switch item.source {
            case .task: ("tasks", "Your tasks")
            case .agent(let session, _): ("agent/\(session)", names[session] ?? "Agent session")
            case .file(let path, _): ("file/\(path)", path)
            }
            if let i = out.firstIndex(where: { $0.id == id }) { out[i].items.append(item) }
            else { out.append(BoardGroup(id: id, title: title, items: [item])) }
        }
        return out
    }

    private func write(_ work: (ProjectBoard) throws -> Void) async {
        guard let board else { return }
        do {
            try work(board)
            error = nil
            saved()
        } catch { self.error = error.localizedDescription }
        await reload()
    }

    func tick(_ item: BoardItem) async {
        await write { try $0.tick(item) }
    }

    func add() async {
        let title = draft
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        await write { try $0.add(title, to: target) }
        if error == nil { draft = "" }
    }

    func beginEdit(_ item: BoardItem) {
        editing = item.source
        editText = item.title
    }

    func commitEdit() async {
        guard let item = items.first(where: { $0.source == editing }) else { return editing = nil }
        let title = editText
        editing = nil
        if title != item.title { await write { try $0.edit(item, title: title) } }
    }
}

struct BoardView: View {
    @Bindable var model: BoardModel

    var body: some View {
        switch model.phase {
        case .loading: InspectorStateView(state: .loading)
        case .noFolder: calm("This pane has no folder yet.")
        case .ssh(let host): calm("The board reads this Mac only. This pane is on \(host).")
        case .failed(let why): InspectorStateView(state: .failed(why))
        case .ready: ready
        }
    }

    private func calm(_ text: String) -> some View {
        InspectorNote(text).padding(T.Spacing.xl).frame(maxHeight: .infinity, alignment: .top)
    }

    private var ready: some View {
        VStack(spacing: 0) {
            HStack(spacing: T.Spacing.m) {
                Image(systemName: "magnifyingglass").foregroundStyle(T.Colors.textTertiary.color)
                TextField("Filter", text: $model.filter).textFieldStyle(.plain)
                    .foregroundStyle(T.Colors.textPrimary.color)
                PanelIconButton(symbol: "arrow.clockwise", label: "Refresh board") { _Concurrency.Task { await model.reload() } }
            }
            .font(T.Typography.body.font)
            .padding(.horizontal, T.Spacing.l)
            .frame(height: 40)
            PanelHairline()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let groups = model.groups
                    if groups.isEmpty {
                        InspectorNote(model.filter.isEmpty ? "Nothing open in this project." : "No item matches.")
                            .padding(.top, T.Spacing.l)
                    }
                    ForEach(groups) { group in
                        HStack(spacing: T.Spacing.m) {
                            Text(group.title).font(T.Typography.windowTitle.font)
                                .foregroundStyle(T.Colors.textPrimary.color).lineLimit(1).truncationMode(.middle)
                            Text("\(group.items.count)").font(T.Typography.body.font).monospacedDigit()
                                .foregroundStyle(T.Colors.textTertiary.color)
                        }
                        .frame(height: 28)
                        .padding(.top, T.Spacing.m)
                        ForEach(group.items) { BoardRow(model: model, item: $0) }
                    }
                }
                .padding(.horizontal, T.Spacing.l)
                .padding(.bottom, T.Spacing.l)
            }
            if let error = model.error {
                Text(error).font(T.Typography.rowMeta.font).foregroundStyle(T.Colors.stateFailed.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, T.Spacing.l).padding(.vertical, T.Spacing.s)
            }
            PanelHairline()
            addBar
        }
    }

    private var addBar: some View {
        HStack(spacing: T.Spacing.m) {
            Image(systemName: "plus").foregroundStyle(T.Colors.textTertiary.color)
            TextField("Add a task", text: $model.draft).textFieldStyle(.plain)
                .foregroundStyle(T.Colors.textPrimary.color)
                .onSubmit { _Concurrency.Task { await model.add() } }
            if !model.files.isEmpty {
                Menu {
                    Button("Your tasks") { model.target = .tasks }
                    ForEach(model.files, id: \.self) { file in Button(file) { model.target = .file(file) } }
                } label: {
                    Text(targetName).foregroundStyle(T.Colors.textSecondary.color)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Where the new item goes")
            }
        }
        .font(T.Typography.body.font)
        .padding(.horizontal, T.Spacing.l)
        .frame(height: 40)
    }

    private var targetName: String {
        if case .file(let name) = model.target { return name }
        return "Your tasks"
    }
}

private struct BoardRow: View {
    @Bindable var model: BoardModel
    let item: BoardItem
    @State private var hovered = false
    @FocusState private var focused: Bool

    private var mark: String {
        switch item.state {
        case .todo: "circle"
        case .doing: "circle.lefthalf.filled"
        case .done: "checkmark.circle"
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: T.Spacing.m) {
            Button { _Concurrency.Task { await model.tick(item) } } label: {
                Image(systemName: mark)
                    .foregroundStyle(item.state == .doing ? T.Colors.accent.color : T.Colors.textTertiary.color)
                    .frame(width: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!item.editable)
            .help(item.editable ? "Tick off" : "The agent ticks its own list")
            .accessibilityLabel("Tick off \(item.title)")
            if model.editing == item.source {
                TextField("Title", text: $model.editText)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onAppear { focused = true }
                    .onSubmit { _Concurrency.Task { await model.commitEdit() } }
                    .onExitCommand { model.editing = nil }
            } else {
                Text(item.title)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture(count: 2) { if item.editable { model.beginEdit(item) } }
            }
            if hovered && model.editing != item.source {
                if item.editable {
                    PanelIconButton(symbol: "pencil", label: "Edit \(item.title)") { model.beginEdit(item) }
                }
                Menu { handMenu } label: {
                    Image(systemName: "paperplane").foregroundStyle(T.Colors.textSecondary.color)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Hand to an agent")
                .accessibilityLabel("Hand \(item.title) to an agent")
            }
        }
        .font(T.Typography.body.font)
        .foregroundStyle(T.Colors.textPrimary.color)
        .padding(.horizontal, T.Spacing.xs)
        .padding(.vertical, T.Spacing.s)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .background(hovered ? T.Colors.rowHover.color : .clear, in: RoundedRectangle(cornerRadius: T.Radius.control))
        .onHover { hovered = $0 }
        .contextMenu {
            if item.editable {
                Button("Tick Off") { _Concurrency.Task { await model.tick(item) } }
                Button("Edit") { model.beginEdit(item) }
            }
            Menu("Hand to") { handMenu }
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.title, forType: .string)
            }
        }
    }

    @ViewBuilder private var handMenu: some View {
        ForEach(model.agents, id: \.self) { agent in
            Button("Hand to \(agent)") { model.handOver(item, agent) }
        }
    }
}

/// The `.board` page of the focused pane's project.
@MainActor final class BoardPage: SidePanelPage {
    let model: BoardModel
    let view: NSView
    private var timer: Timer?
    private var reading = false

    static func register() {
        SidePanelPages.make[.board] = { BoardPage(controller: $0) }
    }

    init(controller: BrattyController) {
        let found = AgentTools.names.filter { AgentTools.path(for: $0) != nil }
        let model = BoardModel(store: ProjectStore(file: controller.paths.stateDir.appendingPathComponent("projects.json")),
                               agents: found.isEmpty ? ["claude"] : found)
        model.saved = { [weak controller] in controller?.dashboardModel?.reload() }
        model.sessions = { [weak controller, weak model] in
            guard let controller, let folder = model?.folder else { return [] }
            return controller.model.workspaces.flatMap(\.panes).compactMap { pane in
                guard let path = controller.sessionFile(of: pane), let cwd = pane.cwd, cwd == folder || cwd.hasPrefix(folder + "/")
                else { return nil }
                let title = pane.title.isEmpty ? String((pane.claudeSessionID ?? pane.id).prefix(8)) : pane.title
                let agent = controller.agent(in: pane)?.rawValue ?? pane.agentKind.rawValue
                return BoardSession(id: pane.id, name: "\(AgentIdentity.name(agent)): \(title)", transcript: path, agent: agent)
            }
        }
        model.handOver = { [weak controller, weak model] item, agent in
            guard let controller, let folder = model?.folder else { return }
            // The dashboard's hand-over: a task keeps its "doing" mark and its session.
            if case .task(let id) = item.source {
                let dashboard = controller.dashboardModel ?? DashboardModel(controller: controller)
                dashboard.reload()
                if !dashboard.handOver(id, to: agent) { model?.error = dashboard.stateError }
            } else {
                do {
                    let prompts = controller.paths.stateDir.appendingPathComponent("prompts")
                    let command = try DashboardModel.handOverCommand(agent: agent, text: item.title, dir: prompts)
                    _ = controller.newWorkspace(cwd: folder, command: command)
                } catch { model?.error = "Could not save the prompt: \(error.localizedDescription)" }
            }
        }
        self.model = model
        let host = NSHostingView(rootView: BoardView(model: model))
        host.sizingOptions = []
        host.safeAreaRegions = []
        view = host
    }

    func follow(_ context: SidePanelContext) {
        model.show(directory: context.directory, ssh: context.ssh?.destination)
        if timer != nil { refresh() }
    }

    func setShown(_ shown: Bool) {
        timer?.invalidate()
        timer = nil
        guard shown else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    private func refresh() {
        // A reload under an open editor would move the line it is writing to.
        guard !reading, model.editing == nil else { return }
        reading = true
        _Concurrency.Task { [weak self] in
            await self?.model.reload()
            self?.reading = false
        }
    }
}
