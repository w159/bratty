import AppKit
import BrattyAgents
import BrattyTokens
import SwiftUI

private typealias C = BrattyTokens.Colors
private typealias S = BrattyTokens.Spacing

extension View {
    func setupText(_ size: CGFloat, _ weight: Font.Weight = .regular, _ color: BrattyTokens.DynamicColor = C.textPrimary) -> some View {
        font(.system(size: size, weight: weight)).foregroundStyle(color.color)
    }

    /// Text fields that look like the search field, not like the system box.
    func setupField(mono: Bool = false) -> some View {
        textFieldStyle(.plain)
            .font(.system(size: mono ? 11.5 : 12.5, design: mono ? .monospaced : .default))
            .padding(.horizontal, S.m).padding(.vertical, 5)
            .background(C.elevatedBackground.color, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(C.border.color, lineWidth: 1))
    }
}

/// Text that names files, with the home folder written as "~".
func setupPaths(_ text: String) -> String {
    text.replacingOccurrences(of: DashPath.home + "/", with: "~/")
}

/// The SF Symbol of a kind of item.
func setupSymbol(_ kind: ItemKind?) -> String {
    switch kind {
    case .skill: "wand.and.stars"
    case .agent: "person.crop.square"
    case .hook: "bolt"
    case .mcp: "server.rack"
    case .plugin: "puzzlepiece.extension"
    case .settings: "slider.horizontal.3"
    case nil: "doc"
    }
}

/// The width of one agent column.
private let markColumn: CGFloat = 52
private let switchColumn: CGFloat = 40
private let menuColumn: CGFloat = 24

/// Skills, agents, hooks, MCP servers, plugins and settings of every agent, in one list.
struct AgentSetupView: View {
    @Bindable var model: AgentSetupModel
    @State private var adding: SetupAdd?
    @State private var syncing = false

    init(model: AgentSetupModel) { self.model = model }

    var body: some View {
        GeometryReader { space in
            // Narrow: the details take the whole width instead of squeezing the list.
            let narrow = space.size.width < 900
            HStack(spacing: 0) {
                if !narrow || model.focused == nil {
                    VStack(spacing: 0) {
                        header
                        content.frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay(alignment: .bottom) { floating }
                    }
                }
                if let row = model.focused {
                    if !narrow { Hairline(vertical: true) }
                    AgentSetupInspector(model: model, row: row).id(row.id)
                        .frame(width: narrow ? space.size.width : min(440, max(340, space.size.width * 0.36)))
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(DashMotion.quick, value: model.focus == nil)
        }
        .background(C.windowBackground.color)
        .onAppear { if !model.loaded { model.reload() } }
        .onReceive(NotificationCenter.default.publisher(for: AgentSetupModel.changed)) { _ in
            if !model.loading && !model.running { model.reload() }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let folders = urls.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("SKILL.md").path) }
            guard let folder = folders.first else { return false }
            adding = .skill(folder.path)
            return true
        }
        .sheet(item: $model.pending) { SetupConfirmSheet(model: model, pending: $0) }
        .background { Color.clear.sheet(item: $adding) { SetupAddSheet(model: model, what: $0) } }
        .background { Color.clear.sheet(isPresented: $syncing) { SetupSyncSheet(model: model) } }
    }

    // MARK: Header

    private var agentNames: [String] {
        model.tab == .library ? model.snapshot.targets : AgentID.allCases.map(\.rawValue)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: "Agent Setup") {
                if model.loading { ProgressView().controlSize(.small) }
                Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Read the files again").accessibilityLabel("Refresh")
                addMenu(.primary)
            }
            VStack(alignment: .leading, spacing: S.l) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: S.xs) {
                        ForEach(SetupTab.allCases) { tabButton($0) }
                    }
                }
                // Nothing to search or filter in an empty tab.
                if model.tab == .settings || !model.rows.isEmpty {
                    if model.loaded && !agentNames.isEmpty { agentChips }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: S.m) { search.frame(minWidth: 200); filters }
                        VStack(alignment: .leading, spacing: S.m) { search; filters }
                    }
                }
            }
            .padding(.horizontal, S.xxl).padding(.bottom, S.l)
        }
    }

    private var search: some View {
        SearchField(text: $model.search, prompt: model.tab == .settings ? "Search keys" : "Search \(model.tab.title)")
    }

    @ViewBuilder private var filters: some View {
        if model.tab != .settings {
            HStack(spacing: 2) {
                ForEach(SetupStateFilter.choices(model.tab), id: \.self) { filter in
                    let on = model.stateFilter == filter
                    Button { model.stateFilter = filter } label: {
                        Text(filter.title(model.tab)).setupText(11.5, on ? .semibold : .regular, on ? C.textPrimary : C.textSecondary)
                            .lineLimit(1).padding(.horizontal, 9).frame(height: 22)
                            .background(on ? C.rowSelected.color : .clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(3)
            .cardSurface(radius: 8)
            .fixedSize()
        }
    }

    /// Each agent with how many of this tab's items it has on; a click shows only that agent's.
    private var agentChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: S.m) {
                ForEach(agentNames, id: \.self) { name in
                    let id = AgentID(rawValue: name)
                    let on = id != nil && model.agentFilter == id
                    let count = model.tab == .settings ? model.snapshot.settings.filter { $0.agent == id }.count : model.onCount(name)
                    Button { model.agentFilter = on ? nil : id } label: {
                        HStack(spacing: S.s) {
                            AgentMark(agent: name, size: 18)
                            Text(AgentIdentity.name(name)).setupText(12, .medium)
                            Text("\(count)").setupText(12, .regular, C.textTertiary).monospacedDigit()
                        }
                        .padding(.leading, 5).padding(.trailing, 10).frame(height: 28)
                        .background(C.elevatedBackground.color, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .strokeBorder((on ? C.accent : C.separator).color, lineWidth: on ? 1.5 : 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(id == nil)
                    .help(id == nil ? "\(count) on in \(AgentIdentity.name(name))" : on ? "Show all agents" : "Show only \(name)")
                    .accessibilityLabel("\(name), \(count) on")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(1)
        }
    }

    private func tabButton(_ tab: SetupTab) -> some View {
        let count = tab == .settings ? model.snapshot.settings.count : model.snapshot.rows[tab]?.count ?? 0
        let on = model.tab == tab
        return Button { model.tab = tab } label: {
            HStack(spacing: S.s) {
                Text(tab.title).setupText(12.5, on ? .semibold : .regular, on ? C.textPrimary : C.textSecondary)
                Text("\(count)").setupText(11, .medium, on ? C.accent : C.textTertiary).monospacedDigit()
            }
            .padding(.horizontal, S.l).frame(height: 28)
            .background(on ? C.rowSelected.color : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func addMenu(_ kind: DashButtonStyle.Kind) -> some View {
        Menu("Add") {
            Button("Skill from folder...") { chooseFolder("Choose a folder that holds SKILL.md") { adding = .skill($0) } }
            Button("New agent...") { adding = .agent }
            Button("Hook...") { adding = .hook }
            Button("MCP server...") { adding = .mcp }
            Button("Plugin or package...") { adding = .plugin }
            Button("Marketplaces...") { adding = .marketplaces }
        }
        .menuStyle(.button).buttonStyle(DashButtonStyle(kind: kind))
        .fixedSize().disabled(model.running)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if !model.loaded {
            VStack(spacing: S.l) {
                ProgressView()
                Text("Reading the agent folders...").setupText(13, .regular, C.textSecondary)
            }
        } else if model.tab == .settings {
            SetupSettingsList(model: model)
        } else if model.tab == .library && model.snapshot.library == nil {
            if let move = model.snapshot.move { moveCard(move).padding(S.l) }
            EmptyState(symbol: "books.vertical", title: "No library yet",
                       text: "A library keeps one copy of your skills and agents and links it into each agent.") {
                HStack(spacing: S.m) {
                    Button("Create...") { chooseFolder("Choose an empty folder for the library") { model.createLibrary(at: $0) } }
                        .buttonStyle(.dashQuiet)
                    Button("Choose Folder...") { chooseFolder("Choose your library folder") { model.chooseLibrary($0) } }
                        .buttonStyle(.dashPrimary)
                }
            }
        } else if model.rows.isEmpty {
            EmptyState(symbol: setupSymbol(model.tab.itemKind),
                       title: "No \(model.tab == .mcp ? "MCP servers" : model.tab.title.lowercased()) yet",
                       text: "Nothing of this kind is in any agent's folder.") { addMenu(.quiet) }
        } else {
            list
        }
    }

    private var list: some View {
        let shown = model.shown
        return VStack(spacing: 0) {
            if model.tab == .library { libraryStatus }
            ForEach(model.snapshot.issues.prefix(3)) { issue in
                Label(setupPaths("\(issue.path): \(issue.message)"), systemImage: "exclamationmark.triangle")
                    .setupText(11, .regular, C.stateFailed).lineLimit(2).padding(.horizontal, S.xxl)
            }
            columns(shown)
            if shown.isEmpty {
                EmptyState(symbol: "line.3.horizontal.decrease.circle", title: "Nothing matches",
                           text: "No item fits the search and filters.") {
                    Button("Clear Filters") { model.search = ""; model.agentFilter = nil; model.stateFilter = .all }
                        .buttonStyle(.dashQuiet)
                }
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                            if model.tab == .library {
                                ForEach(LibraryKind.allCases, id: \.self) { kind in
                                    let group = shown.filter { $0.library?.id.kind == kind }
                                    if !group.isEmpty {
                                        Section { rows(group) } header: { kindHeader(kind, group.count) }
                                    }
                                }
                            } else {
                                rows(shown)
                            }
                        }
                        .padding(.horizontal, S.l)
                        .padding(.bottom, model.selection.isEmpty ? S.l : 84)
                    }
                    .onChange(of: model.focus) { _, id in if let id { scroll.scrollTo(id) } }
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.space) { if let f = model.focus { model.click(f) }; return .handled }
        .onKeyPress(.escape) { model.selection = []; model.focus = nil; return .handled }
        .onKeyPress(.delete) { model.askRemove(removalRows); return .handled }
        .onKeyPress(characters: ["a"]) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            model.selectAll()
            return .handled
        }
    }

    private func rows(_ rows: [SetupRow]) -> some View {
        ForEach(rows) { row in
            SetupRowView(model: model, row: row, names: agentNames)
        }
    }

    private func kindHeader(_ kind: LibraryKind, _ count: Int) -> some View {
        HStack(spacing: S.s) {
            SectionTitle(text: kind == .mcp ? "MCP Servers" : kind.rawValue.capitalized + "s")
            Text("\(count)").setupText(11, .regular, C.textTertiary).monospacedDigit()
            Spacer()
        }
        .padding(.horizontal, S.m).padding(.top, S.l).padding(.bottom, S.xs)
        .background(C.windowBackground.color)
    }

    /// The column header: select all, the legend and the agent names over their marks.
    private func columns(_ shown: [SetupRow]) -> some View {
        let picked = shown.reduce(0) { model.selection.contains($1.id) ? $0 + 1 : $0 }
        return VStack(spacing: 0) {
            HStack(spacing: S.m) {
                SetupCheck(state: picked == 0 ? false : picked == shown.count ? true : nil,
                           label: "Select all shown") { model.selectAll() }
                Text("\(shown.count) shown").setupText(11, .semibold, C.textTertiary).monospacedDigit().fixedSize()
                ViewThatFits(in: .horizontal) {
                    legend
                    Color.clear.frame(height: 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(agentNames, id: \.self) { name in
                    Text(AgentIdentity.name(name)).setupText(10.5, .semibold, C.textTertiary)
                        .lineLimit(1).minimumScaleFactor(0.8).frame(width: markColumn)
                }
                Text("On").setupText(10.5, .semibold, C.textTertiary).frame(width: switchColumn)
                Color.clear.frame(width: menuColumn, height: 1)
            }
            .padding(.horizontal, S.m).frame(height: 28)
            Hairline()
        }
        .padding(.horizontal, S.l)
    }

    private var legend: some View {
        HStack(spacing: S.l) {
            legendItem("On") { RoundedRectangle(cornerRadius: 3).fill(C.textSecondary.color.opacity(0.45)).frame(width: 10, height: 10) }
            legendItem("Off") {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(C.textTertiary.color, style: StrokeStyle(lineWidth: 1, dash: [2.5, 2])).frame(width: 10, height: 10)
            }
            legendItem("Missing: point to add") { Image(systemName: "plus").setupText(9, .bold, C.textTertiary) }
            legendItem("Cannot be added") { Image(systemName: "minus").setupText(9, .regular, C.textTertiary) }
            legendItem("From another agent") { Image(systemName: "link").setupText(9, .bold, C.textSecondary) }
            legendItem("Different") { Circle().fill(DashColor.warning.color).frame(width: 7, height: 7) }
        }
        .lineLimit(1).fixedSize().padding(.leading, S.l)
    }

    private func legendItem(_ word: String, @ViewBuilder sign: () -> some View) -> some View {
        HStack(spacing: S.xs) {
            sign().accessibilityHidden(true)
            Text(word).setupText(10.5, .regular, C.textTertiary)
        }
    }

    private var removalRows: [SetupRow] { model.selected.isEmpty ? model.focused.map { [$0] } ?? [] : model.selected }

    private func move(_ by: Int) -> KeyPress.Result {
        let ids = model.shown.map(\.id)
        guard !ids.isEmpty else { return .ignored }
        let at = model.focus.flatMap(ids.firstIndex(of:))
        model.focus = ids[at.map { min(max($0 + by, 0), ids.count - 1) } ?? 0]
        return .handled
    }

    private func moveCard(_ move: SetupMove) -> some View {
        VStack(alignment: .leading, spacing: S.s) {
            Text("Move the library into Bratty").setupText(13, .semibold)
            Text(setupPaths(move.plan.steps.isEmpty ? move.plan.gaps.joined(separator: "\n") : move.text))
                .setupText(12, .regular, C.textSecondary).fixedSize(horizontal: false, vertical: true)
            Button("Review Move...") { model.askMove() }.buttonStyle(.dashSmallPrimary)
                .disabled(model.running || move.plan.steps.isEmpty)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(S.l)
        .cardSurface()
    }

    private var libraryStatus: some View {
        let differences = model.snapshot.differences.values.reduce(0, +)
        let root = DashPath.show(model.snapshot.library?.root ?? "")
        return VStack(alignment: .leading, spacing: S.m) {
            if let move = model.snapshot.move { moveCard(move) }
            HStack(spacing: S.m) {
                Image(systemName: differences == 0 ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                    .foregroundStyle((differences == 0 ? C.stateDone : C.accent).color).frame(width: 18)
                Text(differences == 0 ? "All agents match the library" : "\(differences) differences")
                    .setupText(13, .semibold).monospacedDigit().lineLimit(1)
                    .help(root)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: S.s) {
                        ForEach(LibraryTarget.allCases.filter { model.snapshot.differences[$0] != nil }, id: \.self) { t in
                            StatusPill(text: "\(AgentIdentity.name(t.rawValue)) \(model.snapshot.differences[t] ?? 0)")
                        }
                    }
                    Color.clear.frame(height: 1)
                }
                Spacer(minLength: 0)
                if differences > 0 {
                    Button("Review...") { syncing = true }.buttonStyle(.dashSmallPrimary).disabled(model.running)
                }
            }
            if !model.snapshot.missingSources.isEmpty {
                problemLine("\(model.snapshot.missingSources.count) entries have no source") {
                    Button("Clean Up \(model.snapshot.missingSources.count) Missing Entries...") { model.askCleanUp() }
                        .buttonStyle(.dashSmall).disabled(model.running)
                }
            }
            ForEach(model.snapshot.problems.prefix(3)) { problem in
                problemLine(setupPaths(problem.message)) {
                    if problem.fix != nil { Button("Fix...") { model.fix(problem) }.buttonStyle(.dashSmall) }
                }
            }
            if model.snapshot.problems.count > 3 {
                Text("and \(model.snapshot.problems.count - 3) more problems").setupText(11, .regular, C.textTertiary)
            }
        }
        .padding(S.l)
        .cardSurface()
        .padding(.horizontal, S.xxl).padding(.bottom, S.m)
    }

    private func problemLine(_ text: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: S.m) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DashColor.warning.color).frame(width: 18)
            Text(text).setupText(12, .regular, C.textSecondary).lineLimit(2).monospacedDigit()
            Spacer(minLength: S.m)
            action()
        }
    }

    // MARK: Floating: result and bulk bar

    private var floating: some View {
        let selected = model.selected
        return VStack(spacing: 0) {
            if model.running || model.failure != nil || model.message != nil { result.padding(.bottom, selected.isEmpty ? S.xl : 0) }
            if !selected.isEmpty && model.tab != .settings { bulkBar(selected) }
        }
        .animation(DashMotion.quick, value: selected.isEmpty)
    }

    private var result: some View {
        HStack(alignment: .firstTextBaseline, spacing: S.l) {
            if model.running {
                ProgressView().controlSize(.small)
                Text("Working...").setupText(12)
            } else if let failure = model.failure {
                Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(C.stateFailed.color)
                Text(setupPaths(failure)).setupText(12).lineLimit(4).textSelection(.enabled)
                dismiss { model.failure = nil }
            } else if let message = model.message {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(C.stateDone.color)
                Text(setupPaths(message)).setupText(12).lineLimit(4).textSelection(.enabled)
                if model.undo != nil {
                    Button("Undo") { Task { await model.runUndo() } }.buttonStyle(.dashSmall).keyboardShortcut("z")
                }
                dismiss { model.message = nil; model.undo = nil }
            }
        }
        .padding(.horizontal, S.xl).padding(.vertical, S.l)
        .cardSurface(edge: C.border, radius: 12)
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .padding(.horizontal, S.xl)
    }

    private func dismiss(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "xmark").setupText(10, .bold, C.textTertiary) }
            .buttonStyle(.plain).accessibilityLabel("Dismiss")
    }

    private func bulkBar(_ rows: [SetupRow]) -> some View {
        let on = model.count(.enable, rows), off = model.count(.disable, rows), removable = model.count(.remove, rows)
        return BulkBar(text: "\(rows.count) selected", clear: { model.selection = [] }) {
            Button("Turn On \(on)") { Task { await model.setOn(rows, true) } }.disabled(on == 0 || model.running)
            Button("Turn Off \(off)") { Task { await model.setOn(rows, false) } }.disabled(off == 0 || model.running)
            if model.tab != .library {
                Menu("Copy to") {
                    ForEach(AgentID.allCases) { agent in
                        Button(AgentIdentity.name(agent.rawValue)) { model.copy(rows, to: agent) }
                    }
                }
                .menuStyle(.button).buttonStyle(.dashQuiet).fixedSize()
                .disabled(model.running)
            }
            Button(model.tab == .library ? "Delete \(removable)..." : "Remove \(removable)...") { model.askRemove(rows) }
                .buttonStyle(.dashDestructive).disabled(removable == 0 || model.running)
                .help(model.tab == .library ? "Delete from the library" : "Remove from the agents")
        }
    }

    private func chooseFolder(_ message: String, _ then: (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = message
        if panel.runModal() == .OK, let url = panel.url { then(url.path) }
    }
}

/// A check box with a mixed state.
struct SetupCheck: View {
    /// nil: some, not all.
    let state: Bool?
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: state == nil ? "minus.square.fill" : state == true ? "checkmark.square.fill" : "square")
                .font(.system(size: 14))
                .foregroundStyle((state == false ? C.textTertiary : C.accent).color)
                .frame(width: 18, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
        .accessibilityValue(state == nil ? "mixed" : state == true ? "selected" : "not selected")
    }
}

/// On, off, or on for some agents only (the knob in the middle).
struct SetupSwitch: View {
    let state: Bool?
    let label: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Capsule()
                .fill(state == false ? C.rowSelected.color : C.accent.color.opacity(state == nil ? 0.5 : 1))
                .frame(width: 30, height: 18)
                .overlay(alignment: state == nil ? .center : state == true ? .trailing : .leading) {
                    Circle().fill(.white).shadow(color: .black.opacity(0.2), radius: 1, y: 0.5)
                        .overlay { if state == nil { Capsule().fill(C.accent.color).frame(width: 7, height: 2) } }
                        .frame(width: 14, height: 14).padding(2)
                }
                .animation(DashMotion.quick, value: state)
                .opacity(enabled ? 1 : 0.5)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(state == nil ? "on for some agents" : state == true ? "on" : "off")
        .help(state == nil ? "On for some agents only; click to turn on everywhere" : state == true ? "Turn off" : "Turn on")
    }
}

/// One agent's mark in a row: filled when on, outline when off, a plus on hover when missing, a dot when different.
struct SetupMarkButton: View {
    let agent: String
    let mark: SetupMark?
    let label: String
    /// Why nothing can be done here, when that is so.
    var reason: String?
    let action: () -> Void
    @State private var hovering = false

    private var words: String {
        switch mark {
        case .on: "on"
        case .off: "off"
        case .missing: "missing, click to add"
        case .differs: "different"
        case .changed: "changed by hand"
        case .extra: "there, but off in the list"
        case .borrowed, .blocked: reason ?? "cannot be changed here"
        case nil: "not there, click to copy"
        }
    }

    var body: some View {
        Button(action: action) {
            Group {
                switch mark {
                case nil, .missing:
                    if hovering {
                        Image(systemName: "plus").setupText(11, .bold, AgentIdentity.color(agent))
                            .frame(width: 20, height: 20)
                            .background(AgentIdentity.color(agent).color.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    } else if mark == .missing {
                        Image(systemName: "plus").setupText(10, .bold, C.textTertiary)
                    } else {
                        Circle().fill(C.textTertiary.color.opacity(0.35)).frame(width: 4, height: 4)
                    }
                case .off:
                    AgentMark(agent: agent, on: false)
                case .borrowed:
                    AgentMark(agent: agent).opacity(0.55).overlay(alignment: .bottomTrailing) {
                        Image(systemName: "link").setupText(8, .bold, C.textSecondary).offset(x: 4, y: 3)
                    }
                case .blocked:
                    Image(systemName: "minus").setupText(9, .regular, C.textTertiary)
                case .on:
                    AgentMark(agent: agent)
                case .differs, .changed, .extra:
                    AgentMark(agent: agent).overlay(alignment: .topTrailing) {
                        Circle().fill(DashColor.warning.color).frame(width: 7, height: 7)
                            .overlay(Circle().strokeBorder(C.windowBackground.color, lineWidth: 1))
                            .offset(x: 3, y: -3)
                    }
                }
            }
            .frame(width: markColumn, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(AgentIdentity.name(agent)): \(words)")
        .accessibilityLabel("\(label) in \(agent): \(words)")
    }
}

/// One row of the list.
private struct SetupRowView: View {
    let model: AgentSetupModel
    let row: SetupRow
    let names: [String]
    @State private var hovering = false

    var body: some View {
        let selected = model.selection.contains(row.id)
        let focused = model.focus == row.id
        VStack(spacing: 0) {
            HStack(spacing: S.m) {
                SetupCheck(state: selected, label: "Select \(row.name)") {
                    model.click(row.id, range: NSEvent.modifierFlags.contains(.shift))
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: S.s) {
                        Text(row.name).setupText(13, .medium).lineLimit(1)
                        if row.isBratty { StatusPill(text: "Bratty", tone: .accent) }
                        if row.linked {
                            Image(systemName: "link").setupText(10, .regular, C.textTertiary)
                                .help("A link to a shared original").accessibilityLabel("Linked")
                        }
                        if !row.differs.isEmpty { StatusPill(text: "differs", tone: .warn) }
                        if row.missingSource { StatusPill(text: "missing source", tone: .bad) }
                        if row.isFolder { StatusPill(text: "whole folder").help("Linked as one folder; it cannot be switched one by one.") }
                    }
                    if !row.detail.isEmpty {
                        Text(setupPaths(row.detail)).setupText(11.5, .regular, C.textSecondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                marks
                Group {
                    if !row.isFolder && (row.library != nil || row.items.contains { $0.enabled != nil }) {
                        SetupSwitch(state: row.isMixed ? nil : row.isOn, label: "\(row.name) on") {
                            let on = row.isMixed || !row.isOn
                            Task { await model.setOn([row], on) }
                        }
                        .disabled(model.running)
                    }
                }
                .frame(width: switchColumn)
                Menu { menu } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: menuColumn)
                    .opacity(hovering || focused || selected ? 1 : 0.4)
                    .accessibilityLabel("Actions for \(row.name)")
            }
            .padding(.horizontal, S.m).frame(height: 46)
            .background(selected || focused ? C.rowSelected.color : hovering ? C.rowHover.color : .clear,
                        in: RoundedRectangle(cornerRadius: BrattyTokens.Radius.row))
            .contentShape(Rectangle())
            .onTapGesture {
                let flags = NSEvent.modifierFlags
                if flags.contains(.shift) || flags.contains(.command) {
                    model.click(row.id, range: flags.contains(.shift))
                } else {
                    model.focus = row.id
                }
            }
            Hairline().padding(.horizontal, S.m).opacity(selected || focused || hovering ? 0 : 1)
        }
        .onHover { hovering = $0 }
        .id(row.id)
    }

    private var marks: some View {
        HStack(spacing: S.m) {
            ForEach(names, id: \.self) { name in
                if row.library != nil && row.marks[name] == nil {
                    Color.clear.frame(width: markColumn, height: 20)
                } else {
                    SetupMarkButton(agent: name, mark: row.marks[name], label: row.name,
                                    reason: AgentID(rawValue: name).flatMap(row.reason)) {
                        Task { await model.tapMark(row, name) }
                    }
                    .disabled(model.running || row.isFolder)
                }
            }
        }
    }

    @ViewBuilder private var menu: some View {
        Button("Show Details") { model.focus = row.id }
        if model.tab != .library {
            Menu("Copy to") {
                ForEach(AgentID.allCases) { agent in
                    Button(AgentIdentity.name(agent.rawValue)) { model.copy([row], to: agent) }
                }
            }
            if model.library != nil && (model.tab == .skill || model.tab == .agent),
               row.items.allSatisfy({ $0.libraryID == nil }) {
                Button("Add to Library...") { model.addToLibrary(row) }
            }
        }
        if model.tab == .plugin, let item = row.items.first {
            Button("Update...") {
                model.ask("Update \(item.name)", "Update", [item.agent]) {
                    ManagePlanner.plugin(.update, item.name, agent: $0, roots: model.roots, environment: model.environment)
                }
            }
        }
        if let path = row.library?.source ?? row.items.first?.path {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        }
        Divider()
        Button(model.tab == .library ? "Delete from Library..." : "Remove...", role: .destructive) { model.askRemove([row]) }
    }
}
