import AppKit
import BrattyProjects
import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

/// Which columns fit in the list's width.
private struct Columns {
    var width: CGFloat
    var branch: Bool { width > 430 }
    var marks: Bool { width > 580 }
    var subject: Bool { width > 760 }
    var nameWidth: CGFloat { subject ? 190 : .infinity }
    var branchWidth: CGFloat { width > 640 ? 150 : 100 }
    var statusWidth: CGFloat { width > 640 ? 150 : 104 }
}

struct DashboardProjects: View {
    @Bindable var model: DashboardModel
    @FocusState private var searching: Bool
    @FocusState private var listFocused: Bool
    @State private var inspectorWidth: CGFloat = 380
    @State private var dragStart: CGFloat?
    @State private var listWidth: CGFloat = 900
    @State private var hovered: String?
    @State private var showRules = false

    var body: some View {
        page.sheet(isPresented: $showRules) { FoldersAndRules(model: model, addFolder: choose) }
    }

    @ViewBuilder private var page: some View {
        if model.state.roots.isEmpty {
            EmptyState(symbol: "folder.badge.plus", title: "Add your projects folder",
                       text: "Bratty finds every git repo below it and keeps an eye on all of them. You can also drop a folder here.") {
                Button("Choose Folder...") { choose() }.buttonStyle(.dashPrimary)
            }
            .dropDestination(for: URL.self) { urls, _ in drop(urls) }
        } else {
            HStack(spacing: 0) {
                list.frame(maxWidth: .infinity)
                if let path = model.focused, let repo = model.repos[path] {
                    Hairline(vertical: true)
                        .overlay(Color.clear.frame(width: 8).contentShape(Rectangle())
                            .pointerStyle(.columnResize)
                            .gesture(DragGesture(coordinateSpace: .global)
                                .onChanged { v in
                                    let start = dragStart ?? inspectorWidth
                                    dragStart = start
                                    inspectorWidth = min(580, max(320, start - v.translation.width))
                                }
                                .onEnded { _ in dragStart = nil }))
                    RepoDetail(model: model, repo: repo).frame(width: inspectorWidth)
                        .task(id: path) { await model.loadDetail() }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(DashMotion.quick, value: model.focused != nil)
            .dropDestination(for: URL.self) { urls, _ in drop(urls) }
        }
    }

    private func drop(_ urls: [URL]) -> Bool {
        Task { for u in urls { await model.addRoot(u) } }
        return !urls.isEmpty
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = true
        p.prompt = "Add"
        if p.runModal() == .OK { _ = drop(p.urls) }
    }

    private var summary: String {
        let all = model.repos.values.filter { model.matches($0, .all) }
        var parts = ["\(all.count) \(all.count == 1 ? "repo" : "repos")"]
        let changed = all.count { $0.changeCount > 0 }, behind = all.count { $0.behind > 0 }, ahead = all.count { $0.ahead > 0 }
        if changed > 0 { parts.append("\(changed) changed") }
        if behind > 0 { parts.append("\(behind) behind") }
        if ahead > 0 { parts.append("\(ahead) to push") }
        return parts.joined(separator: ", ")
    }

    private var list: some View {
        let shown = model.shown
        return VStack(spacing: 0) {
            PageHeader(title: "Projects", subtitle: model.repos.isEmpty ? nil : summary) {
                if model.scanning { ProgressView().controlSize(.small).accessibilityLabel("Scanning") }
                // Icons when the detail pane leaves the list narrow, so the summary stays whole.
                Button { Task { await model.scan() } } label: {
                    if listWidth < 560 { Image(systemName: "arrow.clockwise") } else { Text("Refresh") }
                }
                .keyboardShortcut("r", modifiers: .command).accessibilityLabel("Refresh").help("Refresh (Command-R)")
                Button { Task { await model.run(.fetch, on: shown.map(\.path)) } } label: {
                    if listWidth < 560 { Image(systemName: "arrow.down.circle") } else { Text("Fetch all") }
                }
                .disabled(shown.isEmpty).accessibilityLabel("Fetch all").help("Fetch all")
                Button { showRules = true } label: {
                    if listWidth < 560 { Image(systemName: "line.3.horizontal.decrease") } else { Text("Folders and Rules...") }
                }
                .accessibilityLabel("Folders and Rules").help("Folders to watch, folders to leave out, removed projects")
                Menu {
                    Button("Add Folder...") { choose() }
                    Toggle("Fetch every 15 minutes", isOn: Binding(get: { model.state.autoFetch }, set: { model.setAutoFetch($0) }))
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Folders and fetching")
            }
            HStack(spacing: T.Spacing.m) {
                SearchField(text: $model.search, prompt: "Search repos", focus: $searching)
                    .frame(maxWidth: 300)
                Spacer(minLength: 0)
                Menu("Sort: \(model.sort.rawValue)") {
                    Picker("Sort", selection: $model.sort) {
                        ForEach(RepoSort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.inline)
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            .padding(.horizontal, T.Spacing.xxl)
            chips
            if shown.isEmpty {
                Hairline()
                if model.scanning {
                    ProgressView("Looking for repos...").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.repos.isEmpty {
                    EmptyState(symbol: "folder.badge.questionmark", title: "No repos found",
                               text: "There is no git repo below the folders you added, or the rules leave them all out.") {
                        Button("Folders and Rules...") { showRules = true }.buttonStyle(.dashPrimary)
                    }
                } else {
                    EmptyState(symbol: "magnifyingglass", title: "Nothing matches",
                               text: "No repo matches this search and filter.") {
                        Button("Show All") { model.search = ""; model.filter = .all }.buttonStyle(.dashQuiet)
                    }
                }
            } else {
                columnHeader
                Hairline()
                rows(shown)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listWidth = $0 }
        .overlay(alignment: .bottom) {
            if !model.selection.isEmpty { bulkBar }
        }
        .animation(DashMotion.quick, value: model.selection.isEmpty)
    }

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: T.Spacing.xs) {
                ForEach(RepoFilter.allCases, id: \.self) { f in
                    let count = model.repos.values.count { model.matches($0, f) }
                    let on = model.filter == f
                    // A filter with nothing in it is not offered.
                    if count > 0 || on || f == .all {
                        Button { model.filter = f } label: {
                            HStack(spacing: T.Spacing.s) {
                                Text(f.rawValue).dashText(T.Typography.rowSubtitle, on ? T.Colors.textPrimary : T.Colors.textSecondary)
                                Text("\(count)").dashText(T.Typography.rowMeta, on ? T.Colors.accent : T.Colors.textTertiary)
                                    .monospacedDigit()
                            }
                            .padding(.horizontal, T.Spacing.l - 2).frame(height: 24)
                            .background(on ? T.Colors.accent.color.opacity(0.14) : T.Colors.rowHover.color, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            .padding(.horizontal, T.Spacing.xxl).padding(.vertical, T.Spacing.l)
        }
        .scrollIndicators(.never)
    }

    private var columnHeader: some View {
        let c = Columns(width: listWidth)
        let all = model.visible.map(\.path)
        let every = !all.isEmpty && all.allSatisfy(model.checked.contains)
        return HStack(spacing: T.Spacing.l) {
            SetupCheck(state: every ? true : all.contains(where: model.checked.contains) ? nil : false,
                       label: "Select all") { model.checked = every ? [] : Set(all) }
                .frame(width: 16)
            SectionTitle(text: "Name").frame(maxWidth: c.nameWidth, alignment: .leading)
            if c.branch { SectionTitle(text: "Branch").frame(width: c.branchWidth, alignment: .leading) }
            SectionTitle(text: "Status").frame(width: c.statusWidth, alignment: .leading)
            if c.subject { SectionTitle(text: "Last commit").frame(maxWidth: .infinity, alignment: .leading) }
            if c.marks { SectionTitle(text: "Agents").frame(width: 48, alignment: .leading) }
            SectionTitle(text: "Age").frame(width: 34, alignment: .trailing)
        }
        .lineLimit(1)
        .padding(.horizontal, T.Spacing.xxl).padding(.bottom, T.Spacing.m)
    }

    private func rows(_ shown: [RepoStatus]) -> some View {
        let groups = Dictionary(grouping: shown, by: \.group)
        let order = shown.map(\.group).reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(order, id: \.self) { group in
                        let list = groups[group] ?? []
                        if order.count > 1 || !group.isEmpty { groupHeader(group, count: list.count) }
                        if !model.collapsed.contains(group) {
                            ForEach(Array(list.enumerated()), id: \.element.path) { i, repo in
                                if i > 0 { Hairline().padding(.horizontal, T.Spacing.xxl) }
                                row(repo).id(repo.path)
                            }
                        }
                    }
                }
                // Room under the floating bar.
                .padding(.bottom, model.selection.isEmpty ? T.Spacing.l : 80)
            }
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { step(1, proxy) }
            .onKeyPress(.upArrow) { step(-1, proxy) }
            .onKeyPress(.space) { if let f = model.focused { model.toggle(f) }; return .handled }
            .onKeyPress(.return) { if let f = model.focused { model.open(f, agent: nil) }; return .handled }
            .onKeyPress(.escape) { if model.checked.isEmpty { model.focused = nil } else { model.checked = [] }; return .handled }
            .onKeyPress(.delete) {
                let paths = model.selection.isEmpty ? [model.focused].compactMap { $0 } : model.selection
                model.setHidden(paths, true)
                return .handled
            }
            .onKeyPress(characters: ["a"]) { press in
                guard press.modifiers.contains(.command) else { return .ignored }
                model.checked = Set(model.visible.map(\.path))
                return .handled
            }
        }
    }

    private func step(_ by: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let list = model.visible
        guard !list.isEmpty else { return .handled }
        let at = list.firstIndex { $0.path == model.focused }
        let next = list[min(list.count - 1, max(0, at.map { $0 + by } ?? 0))].path
        model.focused = next
        proxy.scrollTo(next)
        return .handled
    }

    private func groupHeader(_ group: String, count: Int) -> some View {
        let folded = model.collapsed.contains(group)
        return Button {
            withAnimation(DashMotion.quick) {
                if folded { model.collapsed.remove(group) } else { model.collapsed.insert(group) }
            }
        } label: {
            HStack(spacing: T.Spacing.s) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(folded ? 0 : 90))
                    .foregroundStyle(T.Colors.textTertiary.color).frame(width: 16).accessibilityHidden(true)
                SectionTitle(text: group.isEmpty ? "Top level" : plainText(group))
                Text("\(count)").dashText(T.Typography.rowMeta, T.Colors.textTertiary).monospacedDigit()
                Spacer()
            }
            .padding(.horizontal, T.Spacing.xxl).padding(.top, T.Spacing.xl).padding(.bottom, T.Spacing.s)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(folded ? "Opens the group" : "Closes the group")
        .contextMenu {
            if !group.isEmpty { Button("Leave Out This Folder") { model.setRule("/" + group) } }
        }
    }

    private func row(_ r: RepoStatus) -> some View {
        let c = Columns(width: listWidth)
        let focused = model.focused == r.path
        return VStack(alignment: .leading, spacing: T.Spacing.xs) {
            HStack(spacing: T.Spacing.l) {
                SetupCheck(state: model.checked.contains(r.path), label: "Select \(plainText(r.name))") { model.toggle(r.path) }
                    .frame(width: 16)
                HStack(spacing: T.Spacing.s) {
                    Text(plainText(r.name)).dashText(T.Typography.rowTitle).lineLimit(1)
                    if model.state.pinned.contains(r.path) {
                        Image(systemName: "pin.fill").font(.system(size: 9))
                            .foregroundStyle(T.Colors.textTertiary.color).accessibilityLabel("Pinned")
                    }
                    if model.busy.contains(r.path) { ProgressView().controlSize(.mini).accessibilityLabel("Working") }
                }
                .frame(maxWidth: c.nameWidth, alignment: .leading)
                if c.branch {
                    HStack(spacing: T.Spacing.xs) {
                        Image(systemName: "arrow.triangle.branch").font(.system(size: 10))
                            .foregroundStyle(T.Colors.textTertiary.color).accessibilityHidden(true)
                        Text(plainText(r.branch ?? "detached")).dashText(T.Typography.rowSubtitle, T.Colors.textSecondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .frame(width: c.branchWidth, alignment: .leading)
                }
                pills(r).frame(width: c.statusWidth, alignment: .leading).clipped()
                if c.subject {
                    Text(plainText(r.lastCommit?.subject ?? "No commits yet"))
                        .dashText(T.Typography.rowSubtitle, T.Colors.textTertiary).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if c.marks {
                    HStack(spacing: T.Spacing.xs) {
                        ForEach(model.recentAgents(r.path).prefix(2), id: \.self) { AgentMark(agent: $0, size: 18) }
                    }
                    .frame(width: 48, alignment: .leading)
                }
                AgeText(date: r.lastCommit?.date)
            }
            if let failure = model.failures[r.path] ?? r.error {
                Text(plainText(failure)).dashText(T.Typography.rowMeta, T.Colors.stateFailed).lineLimit(2)
                    .padding(.leading, 28).textSelection(.enabled)
            }
        }
        .padding(.horizontal, T.Spacing.m).padding(.vertical, T.Spacing.l - 2)
        .background(focused ? T.Colors.rowSelected.color : hovered == r.path ? T.Colors.rowHover.color : .clear,
                    in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, T.Spacing.xxl - T.Spacing.m)
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? r.path : hovered == r.path ? nil : hovered }
        .onTapGesture { model.focused = r.path; listFocused = true }
        .accessibilityAddTraits(focused ? .isSelected : [])
        .contextMenu {
            ForEach(model.agents, id: \.self) { agent in
                Button("Start \(AgentIdentity.name(agent))") { model.open(r.path, agent: agent) }
            }
            Button("Open Terminal Here") { model.open(r.path, agent: nil) }
            Divider()
            Button(model.state.pinned.contains(r.path) ? "Unpin" : "Pin") { model.setPinned([r.path], !model.state.pinned.contains(r.path)) }
            Button("Remove from List") { model.setHidden([r.path], true) }
        }
    }

    /// Only what is not normal: conflicts, ahead, behind, changes.
    @ViewBuilder private func pills(_ r: RepoStatus) -> some View {
        HStack(spacing: T.Spacing.xs) {
            if r.conflicts > 0 {
                StatusPill(text: "\(r.conflicts) conflicts", symbol: "exclamationmark", tone: .bad)
            } else if r.changeCount > 0 {
                StatusPill(text: "\(r.changeCount) changed", tone: .warn)
            }
            if r.behind > 0 { StatusPill(text: "\(r.behind)", symbol: "arrow.down", tone: .info).help("\(r.behind) behind") }
            if r.ahead > 0 { StatusPill(text: "\(r.ahead)", symbol: "arrow.up", tone: .good).help("\(r.ahead) to push") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(r.ahead) ahead, \(r.behind) behind, \(r.changeCount) changed, \(r.conflicts) conflicts")
    }

    private var bulkBar: some View {
        let paths = model.selection
        let pinned = paths.allSatisfy(model.state.pinned.contains)
        return BulkBar(text: "\(paths.count) selected", clear: { model.checked = [] }) {
            Button("Fetch") { Task { await model.run(.fetch, on: paths) } }
            Button("Pull") { Task { await model.run(.pull, on: paths) } }
            Button("Push...") { model.pushConfirm = paths }
            Button(pinned ? "Unpin" : "Pin") { model.setPinned(paths, !pinned) }
            Button("Remove from List") { model.setHidden(paths, true) }.help("The files stay on disk")
        }
    }
}

/// The inspector for one repo.
private struct RepoDetail: View {
    @Bindable var model: DashboardModel
    let repo: RepoStatus

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: T.Spacing.xl) {
                header
                if let e = model.detailError ?? model.failures[repo.path] {
                    Text(plainText(e, lines: true)).dashText(T.Typography.body, T.Colors.stateFailed).textSelection(.enabled)
                }
                changes
                if !model.commits.isEmpty {
                    section("Recent commits") {
                        ForEach(model.commits.prefix(6), id: \.hash) { c in
                            line(plainText(c.subject), c.date)
                        }
                    }
                }
                sessions
                tasks
            }
            .padding(.horizontal, T.Spacing.xl).padding(.top, T.Spacing.xxxl).padding(.bottom, T.Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(T.Colors.sidebarBackground.color)
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: T.Spacing.m) { SectionTitle(text: title); content() }
    }

    private func line(_ text: String, _ date: Date?) -> some View {
        HStack {
            Text(text).dashText(T.Typography.rowSubtitle).lineLimit(1)
            Spacer(minLength: T.Spacing.m)
            AgeText(date: date)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: T.Spacing.l) {
            VStack(alignment: .leading, spacing: T.Spacing.xs) {
                HStack {
                    Text(plainText(repo.name)).dashText(T.Typography.pageTitle).lineLimit(1)
                    Spacer()
                    Button { model.focused = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).foregroundStyle(T.Colors.textTertiary.color)
                        .accessibilityLabel("Close details").help("Close details (Esc)")
                }
                Text(plainText(DashPath.show(repo.path))).dashText(T.Typography.rowMeta, T.Colors.textTertiary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            HStack(spacing: T.Spacing.m) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 11))
                    .foregroundStyle(T.Colors.textTertiary.color).accessibilityHidden(true)
                Menu(plainText(repo.branch ?? "detached")) {
                    ForEach(model.branches, id: \.self) { b in
                        Button(plainText(b)) { Task { await model.switchBranch(b) } }.disabled(b == repo.branch)
                    }
                }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Branch")
                if repo.behind > 0 { StatusPill(text: "\(repo.behind) behind", symbol: "arrow.down", tone: .info) }
                if repo.ahead > 0 { StatusPill(text: "\(repo.ahead) to push", symbol: "arrow.up", tone: .good) }
            }
            HStack(spacing: T.Spacing.s) {
                Menu {
                    ForEach(model.agents, id: \.self) { a in Button(AgentIdentity.name(a)) { model.open(repo.path, agent: a) } }
                } label: { Label("Start agent", systemImage: "play.fill") }
                    .menuStyle(.button).buttonStyle(.dashSmallPrimary).fixedSize()
                Button("Fetch") { Task { await model.run(.fetch, on: [repo.path]) } }.buttonStyle(.dashSmall)
                Button("Pull") { Task { await model.run(.pull, on: [repo.path]) } }.buttonStyle(.dashSmall)
                Button("Push...") { model.pushConfirm = [repo.path] }.buttonStyle(.dashSmall)
                Menu {
                    Button("Open Terminal Here") { model.open(repo.path, agent: nil) }
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: repo.path)])
                    }
                    if let url = repo.webURL, url.scheme == "https" {
                        Button(url.host == "github.com" ? "Open on GitHub" : "Open on the Web") { NSWorkspace.shared.open(url) }
                    }
                    Divider()
                    Button("Remove from List") { model.setHidden([repo.path], true) }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Open")
                if model.busy.contains(repo.path) { ProgressView().controlSize(.small) }
            }
            .disabled(model.busy.contains(repo.path))
        }
    }

    private func kindColor(_ kind: String) -> BrattyTokens.DynamicColor {
        switch kind.lowercased().first {
        case "a", "u": DashColor.added
        case "d", "c": DashColor.removed
        default: DashColor.warning
        }
    }

    private var changes: some View {
        section(model.changes.isEmpty ? "Changes" : "Changes  \(model.changes.count)") {
            if model.changes.isEmpty {
                Text(repo.changeCount == 0 ? "Nothing to commit." : "Reading changes...")
                    .dashText(T.Typography.body, T.Colors.textSecondary)
            } else {
                Card(padding: T.Spacing.m) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(model.changes) { f in
                            HStack(spacing: T.Spacing.m) {
                                SetupCheck(state: model.chosen.contains(f.id), label: "Include \(plainText(f.path))") {
                                    if model.chosen.remove(f.id) == nil { model.chosen.insert(f.id) }
                                }
                                Button { Task { await model.showDiff(f) } } label: {
                                    HStack {
                                        Text(plainText(f.path)).dashText(T.Typography.rowSubtitle).lineLimit(1).truncationMode(.head)
                                        Spacer(minLength: T.Spacing.m)
                                        Text(f.kind.rawValue).dashText(T.Typography.rowMeta, kindColor(f.kind.rawValue))
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, T.Spacing.s).frame(height: 24)
                            .background(model.diff?.file == f.path ? T.Colors.rowSelected.color : .clear,
                                        in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                }
                if let diff = model.diff { DiffView(text: diff.text) }
                VStack(alignment: .trailing, spacing: T.Spacing.m) {
                    TextField("Commit message", text: $model.message, axis: .vertical)
                        .textFieldStyle(.plain).font(T.Typography.field.font).lineLimit(2...5)
                        .padding(T.Spacing.m + 1).cardSurface(edge: T.Colors.border, radius: 7)
                    Button(model.chosen.count == 1 ? "Commit 1 file" : "Commit \(model.chosen.count) files") {
                        Task { await model.commit() }
                    }
                    .buttonStyle(.dashPrimary)
                    .disabled(model.chosen.isEmpty || model.message.trimmingCharacters(in: .whitespaces).isEmpty
                              || model.busy.contains(repo.path))
                }
            }
        }
    }

    @ViewBuilder private var sessions: some View {
        let list = model.sessions.filter { $0.cwd == repo.path || $0.cwd?.hasPrefix(repo.path + "/") == true }
        if !list.isEmpty {
            section("Sessions here") {
                ForEach(list.prefix(5), id: \.id) { s in
                    Button { model.resume(s.id) } label: {
                        HStack(spacing: T.Spacing.m) {
                            AgentMark(agent: s.agent.rawValue, size: 18)
                            line(plainText(HistoryModel.title(s)), s.updatedAt)
                        }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Resume")
                }
            }
        }
    }

    /// The user's own tasks, kept on the right sidebar's Board page.
    @ViewBuilder private var tasks: some View {
        let list = model.state.tasks.filter { $0.repo == repo.path && $0.state != .done }
        if !list.isEmpty { section("Your tasks") {
            ForEach(list) { t in
                HStack {
                    Text(plainText(t.title)).dashText(T.Typography.rowSubtitle).lineLimit(1)
                    Spacer(minLength: T.Spacing.m)
                    StatusPill(text: t.state == .doing ? "Doing" : "To do", tone: t.state == .doing ? .info : .neutral)
                }
            }
        } }
    }
}

/// A unified diff with added and removed lines tinted. The text is untrusted and shown as it is.
private struct DiffView: View {
    let text: String

    var body: some View {
        // ponytail: the first 300 lines; a longer diff belongs in the terminal.
        let all = text.trimmingCharacters(in: .newlines).split(separator: "\n", omittingEmptySubsequences: false)
        // The file is named above; git's header lines say nothing more.
        let lines = all.drop { !$0.hasPrefix("@@") }.isEmpty ? all.prefix(300) : all.drop { !$0.hasPrefix("@@") }.prefix(300)
        ScrollView([.horizontal, .vertical]) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    let added = line.hasPrefix("+") && !line.hasPrefix("+++")
                    let removed = line.hasPrefix("-") && !line.hasPrefix("---")
                    let color = added ? DashColor.added : removed ? DashColor.removed
                        : line.hasPrefix("@@") ? DashColor.link : T.Colors.textSecondary
                    Text(verbatim: String(line.prefix(400)))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle((added || removed ? T.Colors.textPrimary : color).color)
                        .fixedSize()
                        .padding(.horizontal, T.Spacing.m).frame(height: 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(added || removed ? color.color.opacity(0.16) : .clear)
                }
            }
            .frame(minWidth: 340, alignment: .leading)
            .padding(.vertical, T.Spacing.s)
            .textSelection(.enabled)
        }
        .scrollIndicators(.never)
        .frame(height: min(240, CGFloat(lines.count) * 16 + 14))
        .background(T.Colors.windowBackground.color, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(T.Colors.separator.color))
    }
}
