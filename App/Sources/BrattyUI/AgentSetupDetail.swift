import AppKit
import BrattyAgents
import BrattyTokens
import SwiftUI

private typealias C = BrattyTokens.Colors
private typealias S = BrattyTokens.Spacing

/// The one confirmation: what happens to what, in words; the technical steps behind "Show details".
struct SetupConfirmSheet: View {
    let model: AgentSetupModel
    let pending: SetupPending
    @State private var details: Bool

    init(model: AgentSetupModel, pending: SetupPending) {
        self.model = model
        self.pending = pending
        _details = State(initialValue: pending.effects.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: S.l) {
            Text(setupPaths(pending.title)).setupText(17, .semibold)
            VStack(alignment: .leading, spacing: S.xs) {
                ForEach(pending.notes, id: \.self) { Text(setupPaths($0)).setupText(12.5, .regular, C.textSecondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            if !pending.effects.isEmpty { effects }
            if details { steps }
            ForEach(Array(pending.gaps.enumerated()), id: \.offset) { _, gap in
                Label(setupPaths(gap), systemImage: "info.circle").setupText(11.5, .regular, C.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: S.m) {
                if !pending.effects.isEmpty {
                    Button { details.toggle() } label: {
                        Label(details ? "Hide details" : "Show details", systemImage: details ? "chevron.down" : "chevron.right")
                            .setupText(12, .regular, C.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button("Cancel") { model.pending = nil }.buttonStyle(.dashQuiet).keyboardShortcut(.cancelAction)
                if let other = pending.alternate {
                    Button(other.label) { Task { await model.apply(pending, alternate: true) } }.buttonStyle(.dashQuiet)
                }
                Button(pending.confirm) { Task { await model.apply(pending) } }
                    .buttonStyle(DashButtonStyle(kind: pending.destructive ? .destructive : .primary))
                    .keyboardShortcut(.defaultAction).disabled(!pending.canApply || model.running)
            }
        }
        .padding(S.xxl).frame(width: 560)
        .background(C.windowBackground.color)
    }

    private var effects: some View {
        let list = VStack(spacing: 0) {
            ForEach(pending.effects) { effect in
                HStack(spacing: S.l) {
                    Image(systemName: setupSymbol(effect.kind)).setupText(14, .regular, C.textSecondary).frame(width: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(effect.name).setupText(12.5, .medium).lineLimit(1)
                        Text(effect.what).setupText(11.5, .regular, C.textSecondary).lineLimit(2).truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: S.m)
                    HStack(spacing: S.xs) {
                        ForEach(effect.agent.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }, id: \.self) {
                            AgentMark(agent: $0, size: 18)
                        }
                    }
                }
                .padding(.horizontal, S.l).padding(.vertical, S.m)
                if effect.id != pending.effects.last?.id { Hairline().padding(.horizontal, S.l) }
            }
        }
        return Group {
            if pending.effects.count > 5 { ScrollView { list }.frame(height: 260) } else { list }
        }
        .cardSurface()
    }

    private var steps: some View {
        let lines = VStack(alignment: .leading, spacing: S.m) {
            ForEach(Array(pending.lines.enumerated()), id: \.offset) { _, line in
                Text(setupPaths(line)).font(.system(size: 11, design: .monospaced)).foregroundStyle(C.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(S.l)
        return Group {
            if pending.lines.count > 4 { ScrollView { lines }.frame(height: 170) } else { lines }
        }
        .cardSurface()
    }
}

/// Sync is never blind: the differences per agent, and the owner picks.
struct SetupSyncSheet: View {
    let model: AgentSetupModel
    @State private var picked: Set<LibraryTarget> = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let targets = LibraryTarget.allCases.filter { model.snapshot.differences[$0] != nil }
        VStack(alignment: .leading, spacing: S.l) {
            Text("Review and sync").setupText(17, .semibold)
            Text("Pick the agents to bring in line with the library. The next step lists every change.")
                .setupText(12.5, .regular, C.textSecondary).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(targets, id: \.self) { target in
                    let on = picked.contains(target)
                    HStack(spacing: S.l) {
                        SetupCheck(state: on, label: target.rawValue) {
                            if on { picked.remove(target) } else { picked.insert(target) }
                        }
                        AgentMark(agent: target.rawValue)
                        Text(AgentIdentity.name(target.rawValue)).setupText(13, .medium)
                        Spacer()
                        Text("\(model.snapshot.differences[target] ?? 0) changes").setupText(12, .regular, C.textSecondary)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, S.l).frame(height: 38)
                    if target != targets.last { Hairline().padding(.horizontal, S.l) }
                }
            }
            .cardSurface()
            HStack(spacing: S.m) {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.dashQuiet).keyboardShortcut(.cancelAction)
                Button("Show Changes") {
                    dismiss()
                    model.askSync(LibraryTarget.allCases.filter(picked.contains))
                }
                .buttonStyle(.dashPrimary).keyboardShortcut(.defaultAction).disabled(picked.isEmpty)
            }
        }
        .padding(S.xxl).frame(width: 420)
        .background(C.windowBackground.color)
    }
}

enum SetupAdd: Identifiable {
    case skill(String), agent, hook, mcp, plugin, marketplaces
    var id: String { String(describing: self) }
}

struct SetupAddSheet: View {
    let model: AgentSetupModel
    let what: SetupAdd
    @State private var agents: Set<AgentID> = [.claude]
    @State private var name = ""
    @State private var text = ""
    @State private var prompt = ""
    @Environment(\.dismiss) private var dismiss

    private var title: String {
        switch what {
        case let .skill(path): "Add the skill \((path as NSString).lastPathComponent)"
        case .agent: "New agent"
        case .hook: "New hook"
        case .mcp: "New MCP server"
        case .plugin: "Install a plugin or package"
        case .marketplaces: "Marketplaces"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: S.l) {
            Text(title).setupText(17, .semibold)
            HStack(spacing: S.m) {
                ForEach(AgentID.allCases) { agent in
                    let on = agents.contains(agent)
                    Button { if on { agents.remove(agent) } else { agents.insert(agent) } } label: {
                        HStack(spacing: S.s) {
                            AgentMark(agent: agent.rawValue, size: 18, on: on)
                            Text(AgentIdentity.name(agent.rawValue)).setupText(12, .medium, on ? C.textPrimary : C.textSecondary)
                        }
                        .padding(.leading, 5).padding(.trailing, 10).frame(height: 28)
                        .background(C.elevatedBackground.color, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .strokeBorder((on ? C.accent : C.separator).color, lineWidth: on ? 1.5 : 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            switch what {
            case .skill:
                EmptyView()
            case .agent:
                labeled("Name") { TextField("code-reviewer", text: $name).setupField() }
                labeled("Description") { TextField("When to use this agent", text: $text).setupField() }
                labeled("Prompt") {
                    SetupCodeEditor(text: $prompt, path: "agent.md", label: "Prompt").frame(height: 160)
                        .background(C.elevatedBackground.color).clipShape(RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(C.border.color, lineWidth: 1))
                }
            case .hook:
                labeled("Event") { TextField("For example Stop", text: $name).setupField() }
                labeled("Matcher") { TextField("Optional", text: $text).setupField(mono: true) }
                labeled("Command") { TextField("The command to run", text: $prompt).setupField(mono: true) }
                Text("A hook runs this command by itself, without asking, each time the event fires.")
                    .setupText(11, .regular, C.textSecondary)
            case .mcp:
                labeled("Name") { TextField("docs-search", text: $name).setupField() }
                labeled("Target") { TextField("Command line or http(s) URL", text: $text).setupField(mono: true) }
                Text("Do not type secrets here: arguments are visible to other processes.")
                    .setupText(11, .regular, C.textSecondary)
            case .plugin:
                TextField("Plugin, plugin@marketplace, or package", text: $name).setupField()
            case .marketplaces:
                TextField("owner/repo or URL to add, or a name to remove", text: $name).setupField()
                HStack {
                    Button("List") { Task { await list() } }
                    Button("Remove...") { marketplace(.remove, "Remove Marketplace") }.disabled(name.isEmpty)
                    Button("Refresh...") { marketplace(.refresh, "Refresh Marketplaces") }
                }
                if !model.marketplaces.isEmpty {
                    ScrollView { Text(model.marketplaces).font(.system(size: 11, design: .monospaced)).textSelection(.enabled) }
                        .frame(height: 120)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.dashQuiet).keyboardShortcut(.cancelAction)
                Button("Continue") { submit() }.buttonStyle(.dashPrimary).keyboardShortcut(.defaultAction)
                    .disabled(agents.isEmpty || !ready || model.running)
            }
        }
        .buttonStyle(.dashQuiet)
        .padding(S.xxl).frame(width: 480)
        .background(C.windowBackground.color)
    }

    private func labeled(_ title: String, @ViewBuilder field: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: S.l) {
            Text(title).setupText(12, .medium, C.textSecondary).frame(width: 74, alignment: .trailing)
            field()
        }
    }

    private var ready: Bool {
        switch what {
        case .skill: true
        case .hook: !name.isEmpty && !prompt.isEmpty
        case .mcp: !name.isEmpty && !text.isEmpty
        default: !name.isEmpty
        }
    }

    private var picked: [AgentID] { AgentID.allCases.filter(agents.contains) }

    private func list() async {
        model.marketplaces = ""
        for agent in picked { await model.listMarketplaces(agent) }
    }

    private func marketplace(_ action: MarketplaceAction, _ label: String) {
        dismiss()
        model.ask(label, label, picked) { ManagePlanner.marketplace(action, name, agent: $0, roots: model.roots) }
    }

    private func submit() {
        dismiss()
        let n = name.trimmingCharacters(in: .whitespaces)
        let roots = model.roots
        switch what {
        case let .skill(path):
            model.ask(title, "Add Skill", picked) { ManagePlanner.addSkill(from: path, agent: $0, roots: roots) }
        case .agent:
            model.ask(title, "Add Agent", picked) {
                ManagePlanner.newAgent(n, description: text, prompt: prompt, agent: $0, roots: roots)
            }
        case .hook:
            model.ask(title, "Add Hook", picked) {
                ManagePlanner.addHook(event: n, matcher: text, command: prompt, agent: $0, roots: roots)
            }
        case .mcp:
            model.ask(title, "Add Server", picked) { ManagePlanner.addMCP(n, target: text, agent: $0, roots: roots) }
        case .plugin:
            model.ask(title, "Install", picked) {
                ManagePlanner.plugin(.install, n, agent: $0, roots: roots, environment: model.environment)
            }
        case .marketplaces:
            marketplace(.add, "Add Marketplace")
        }
    }
}

/// A monospaced text view with line numbers (the editor tabs' text view and ruler).
struct SetupCodeEditor: NSViewRepresentable {
    @Binding var text: String
    let path: String
    let label: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = CodeTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        view.textColor = C.textPrimary.nsColor
        view.insertionPointColor = C.textPrimary.nsColor
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 4, height: 6)
        view.setAccessibilityLabel(label)
        scroll.drawsBackground = false
        let ruler = LineNumberRuler(textView: view, background: C.elevatedBackground.nsColor)
        ruler.ruleThickness = 34
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
        SyntaxColors.apply(to: view, path: path)
        scroll.verticalRulerView?.needsDisplay = true
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SetupCodeEditor
        init(_ parent: SetupCodeEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
            SyntaxColors.apply(to: view, path: parent.path)
            view.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            (notification.object as? NSTextView)?.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }
    }
}

/// The editor of one file with Save and Revert; it fills the height it is given.
struct SetupFileEditor: View {
    let model: AgentSetupModel
    let path: String
    let agent: AgentID
    /// Who else reads this file.
    var sharedBy: [String] = []
    @State private var old: String?
    @State private var text = ""
    @State private var error: String?

    private var dirty: Bool { old != nil && text != old }

    var body: some View {
        VStack(alignment: .leading, spacing: S.m) {
            HStack(spacing: S.s) {
                Image(systemName: "doc.text").setupText(11, .regular, C.textTertiary).accessibilityHidden(true)
                Text((path as NSString).lastPathComponent).setupText(12, .semibold).lineLimit(1)
                    .help(DashPath.show(path))
                if dirty { StatusPill(text: "Edited", tone: .warn) }
                Spacer(minLength: 0)
            }
            if sharedBy.count > 1 {
                HStack(spacing: S.s) {
                    ForEach(sharedBy, id: \.self) { AgentMark(agent: $0, size: 16) }
                    Text("Shared: saving changes it for \(ListFormatter.localizedString(byJoining: sharedBy.map(AgentIdentity.name))).")
                        .setupText(11, .regular, C.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let error { Text(setupPaths(error)).setupText(11, .regular, C.stateFailed).textSelection(.enabled) }
            SetupCodeEditor(text: $text, path: path, label: "Contents of \(DashPath.show(path))")
                .background(C.elevatedBackground.color)
                .clipShape(RoundedRectangle(cornerRadius: BrattyTokens.Radius.row))
                .overlay(RoundedRectangle(cornerRadius: BrattyTokens.Radius.row).strokeBorder(C.border.color, lineWidth: 1))
                .frame(minHeight: 140, maxHeight: .infinity)
            HStack(spacing: S.m) {
                Spacer()
                Button("Revert") { read() }.buttonStyle(.dashQuiet).disabled(!dirty)
                Button("Save") {
                    Task {
                        if await model.save(path, old: old, new: text, agent: agent) { read() }
                        else { error = model.failure }
                    }
                }
                .buttonStyle(.dashPrimary).keyboardShortcut("s").disabled(!dirty || model.running)
            }
        }
        .onAppear { read() }
    }

    private func read() {
        do {
            old = try ManagePlanner.fileContents(path)
            text = old ?? ""
            error = nil
        } catch {
            old = nil
            self.error = "\(path) could not be read."
        }
    }
}

struct AgentSetupInspector: View {
    let model: AgentSetupModel
    let row: SetupRow
    @State private var shown: AgentID?
    @State private var target = ""
    @State private var savedTarget = ""
    @State private var event = ""
    @State private var matcher = ""
    @State private var command = ""

    private var item: AgentItem? { row.items.first { $0.agent == shown } ?? row.items.first }

    /// The library's editable file: the agent or command itself, or a skill's SKILL.md.
    private var librarySource: String? {
        guard let source = row.library?.source else { return nil }
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source, isDirectory: &folder) else { return nil }
        if !folder.boolValue { return source }
        let skill = source + "/SKILL.md"
        return FileManager.default.fileExists(atPath: skill) ? skill : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: S.l) {
            title
            if row.isBratty {
                Text("Without this hook, panes no longer show when the agent is working, done or waiting.")
                    .setupText(11.5, .regular, C.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if row.library != nil {
                libraryBody
            } else {
                places
                if !row.differs.isEmpty { differences }
                editor
            }
        }
        .padding(S.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(C.sidebarBackground.color)
        .onAppear { fill() }
    }

    private var title: some View {
        HStack(alignment: .top, spacing: S.l) {
            Image(systemName: setupSymbol(row.library.flatMap { ItemKind(rawValue: $0.id.kind.rawValue) } ?? row.items.first?.kind))
                .setupText(16, .regular, C.textSecondary).frame(width: 34, height: 34).cardSurface(radius: 9)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).setupText(16, .semibold).textSelection(.enabled).lineLimit(2)
                if !row.detail.isEmpty {
                    Text(setupPaths(row.detail)).setupText(12, .regular, C.textSecondary).textSelection(.enabled)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button { model.focus = nil } label: {
                Image(systemName: "xmark").setupText(11, .bold, C.textTertiary).frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Close details")
        }
    }

    private var places: some View {
        VStack(spacing: 0) {
            ForEach(row.items) { i in
                HStack(alignment: .top, spacing: S.m) {
                    AgentMark(agent: i.agent.rawValue, on: i.enabled != false)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: S.s) {
                            Text(AgentIdentity.name(i.agent.rawValue)).setupText(12, .medium)
                            if i.enabled == false { StatusPill(text: "off") }
                            if row.differs.contains(i.agent) { StatusPill(text: "different", tone: .warn) }
                        }
                        place(i.path)
                        if let t = i.linkTarget { place("links to " + t) }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, S.l).padding(.vertical, S.m)
                if i.id != row.items.last?.id { Hairline().padding(.horizontal, S.l) }
            }
            ForEach(AgentID.allCases.filter { row.reason($0) != nil }) { agent in
                Hairline().padding(.horizontal, S.l)
                HStack(alignment: .top, spacing: S.m) {
                    AgentMark(agent: agent.rawValue, on: row.marks[agent.rawValue]?.isOn == true)
                    Text(setupPaths(row.reason(agent) ?? "")).setupText(11.5, .regular, C.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, S.l).padding(.vertical, S.m)
            }
        }
        .cardSurface()
    }

    private func place(_ path: String) -> some View {
        Text(setupPaths(path)).setupText(11, .regular, C.textTertiary)
            .lineLimit(2).truncationMode(.middle).textSelection(.enabled).help(setupPaths(path))
    }

    @ViewBuilder private var libraryBody: some View {
        if let library = row.library {
            VStack(spacing: 0) {
                ForEach(LibraryTarget.allCases.filter { row.marks[$0.rawValue] != nil }, id: \.self) { t in
                    let mark = row.marks[t.rawValue]!
                    HStack(spacing: S.m) {
                        AgentMark(agent: t.rawValue, size: 18, on: mark != .off && mark != .missing)
                        Text(AgentIdentity.name(t.rawValue)).setupText(12, .medium)
                        Spacer()
                        StatusPill(text: mark == .changed ? "changed by hand" : mark == .extra ? "off in the list" : "\(mark)",
                                   tone: mark == .on ? .good : mark == .off ? .neutral : .warn)
                    }
                    .padding(.horizontal, S.l).frame(height: 30)
                }
            }
            .padding(.vertical, S.xs).cardSurface()
            place(library.source)
            if let source = librarySource {
                let users = row.marks.filter { $0.value == .on }.keys.sorted()
                SetupFileEditor(model: model, path: source, agent: users.compactMap(AgentID.init).first ?? .claude,
                                sharedBy: users).id(source)
            } else if row.missingSource {
                Text("The source of this entry is gone.").setupText(12, .regular, C.stateFailed)
            }
        }
    }

    private var differences: some View {
        VStack(alignment: .leading, spacing: S.m) {
            Label("The agents do not have the same version.", systemImage: "exclamationmark.triangle.fill")
                .setupText(12, .medium, DashColor.warning)
            Picker("Version", selection: Binding(get: { item?.agent ?? .claude }, set: { shown = $0; fill() })) {
                ForEach(row.items.map(\.agent), id: \.self) { Text(AgentIdentity.name($0.rawValue)).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            if let source = item?.agent {
                ForEach(row.items.map(\.agent).filter { $0 != source }, id: \.self) { other in
                    Button("Use the \(AgentIdentity.name(source.rawValue)) one in \(AgentIdentity.name(other.rawValue))...") {
                        model.copy([row], to: other, from: source)
                    }
                    .buttonStyle(.dashSmall)
                }
            }
        }
    }

    /// The agents whose file is this same file, through links or a shared folder.
    private func sharing(_ path: String) -> [String] {
        func real(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
        let wanted = real(path)
        return row.items.filter { real($0.path) == wanted }.map(\.agent.rawValue)
    }

    @ViewBuilder private var editor: some View {
        if let item {
            if item.kind == .mcp {
                Text("Command or URL (\(AgentIdentity.name(item.agent.rawValue)))").setupText(11, .semibold, C.textTertiary)
                TextField("Command line or URL", text: $target, axis: .vertical).setupField(mono: true)
                HStack {
                    Spacer()
                    Button("Save") { Task { await model.saveMCP(item.name, target: target, agent: item.agent) } }
                        .buttonStyle(.dashPrimary).disabled(model.running || target == savedTarget)
                }
            } else if let hook = item.hook {
                Text("Hook (\(AgentIdentity.name(item.agent.rawValue)))").setupText(11, .semibold, C.textTertiary)
                Picker("Event", selection: $event) {
                    ForEach(ManagePlanner.hookEvents(item.agent), id: \.self) { Text($0).tag($0) }
                }
                Text("Matcher (optional)").setupText(11, .medium, C.textSecondary)
                TextField("Every tool", text: $matcher).setupField(mono: true).accessibilityLabel("Matcher")
                Text("Command").setupText(11, .medium, C.textSecondary)
                TextField("Command", text: $command, axis: .vertical).setupField(mono: true)
                HStack {
                    Spacer()
                    Button("Save Hook") {
                        Task { await model.saveHook(hook, event: event, matcher: matcher, command: command) }
                    }
                    .buttonStyle(.dashQuiet)
                    .disabled(model.running || command.isEmpty
                              || event == hook.event && matcher == (hook.matcher ?? "") && command == hook.command)
                }
            }
            if item.kind == .skill || item.kind == .agent || item.kind == .hook {
                SetupFileEditor(model: model, path: item.path, agent: item.agent, sharedBy: sharing(item.path)).id(item.id)
            }
        }
    }

    private func fill() {
        guard let item else { return }
        if item.kind == .mcp {
            target = ManagePlanner.mcpTarget(item.name, agent: item.agent, roots: model.roots)
            savedTarget = target
        }
        if let h = item.hook {
            event = h.event
            matcher = h.matcher ?? ""
            command = h.command
        }
    }
}

/// Per agent: each key with its value, edited in place.
struct SetupSettingsList: View {
    let model: AgentSetupModel
    @State private var editing: (path: String, agent: AgentID)?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: S.xl) {
                ForEach(AgentID.allCases.filter { model.agentFilter == nil || model.agentFilter == $0 }) { agent in
                    section(agent)
                }
            }
            .padding(.horizontal, S.xxl).padding(.bottom, S.xxl)
        }
        .sheet(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            if let editing {
                VStack(alignment: .leading, spacing: S.l) {
                    SetupFileEditor(model: model, path: editing.path, agent: editing.agent)
                    HStack {
                        Spacer()
                        Button("Close") { self.editing = nil }.buttonStyle(.dashQuiet).keyboardShortcut(.cancelAction)
                    }
                }
                .padding(S.xl).frame(width: 640, height: 500)
                .background(C.windowBackground.color)
            }
        }
    }

    private func section(_ agent: AgentID) -> some View {
        let rows = model.settings.filter { $0.agent == agent }
        let file = model.snapshot.settingsFiles[agent] ?? ""
        return VStack(alignment: .leading, spacing: S.m) {
            HStack(spacing: S.m) {
                AgentMark(agent: agent.rawValue)
                Text(AgentIdentity.name(agent.rawValue)).setupText(14, .semibold)
                Text(DashPath.show(file)).setupText(11, .regular, C.textTertiary).lineLimit(1).truncationMode(.middle)
                Spacer()
                if FileManager.default.fileExists(atPath: file) {
                    Button("Edit File") { editing = (file, agent) }.buttonStyle(.dashSmall)
                }
            }
            VStack(spacing: 0) {
                ForEach(rows) { setting in
                    SetupSettingRow(model: model, setting: setting) { editing = (setting.file, agent) }
                        .id(setting.id + setting.value)
                    Hairline().padding(.horizontal, S.l)
                }
                if rows.isEmpty {
                    Text(model.search.isEmpty ? "No settings keys yet." : "No key matches.")
                        .setupText(12, .regular, C.textSecondary).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(S.l)
                    Hairline().padding(.horizontal, S.l)
                }
                SetupAddKey(model: model, agent: agent)
            }
            .cardSurface()
        }
    }
}

struct SetupSettingRow: View {
    let model: AgentSetupModel
    let setting: SetupSetting
    let editFile: () -> Void
    @State private var value: String
    @State private var reveal = false

    init(model: AgentSetupModel, setting: SetupSetting, editFile: @escaping () -> Void) {
        self.model = model
        self.setting = setting
        self.editFile = editFile
        _value = State(initialValue: setting.value)
    }

    var body: some View {
        let secret = ManagePlanner.looksSecret(setting.key, setting.value)
        VStack(alignment: .leading, spacing: S.xs) {
            HStack(spacing: S.m) {
                Text(setting.key).setupText(12, .medium).lineLimit(1).truncationMode(.middle)
                    .frame(width: 170, alignment: .leading).help(setting.key)
                if secret && !reveal {
                    Text(String(repeating: "\u{2022}", count: 8)).setupText(12, .regular, C.textSecondary)
                        .padding(.horizontal, S.m).frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel("Hidden value")
                } else if setting.editable {
                    TextField(setting.key, text: $value).setupField(mono: true)
                        .onSubmit { Task { await model.setSetting(setting.key, value, agent: setting.agent) } }
                    if value != setting.value {
                        Button("Save") { Task { await model.setSetting(setting.key, value, agent: setting.agent) } }
                            .buttonStyle(.dashSmallPrimary).disabled(model.running)
                    }
                } else {
                    Text(value.isEmpty ? "A table; edit it in the file" : setupPaths(value))
                        .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(C.textSecondary.color).lineLimit(1)
                        .padding(.horizontal, S.m).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: S.m) {
                    if secret {
                        Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash" : "eye") }
                            .buttonStyle(.plain).accessibilityLabel(reveal ? "Hide value" : "Show value")
                    }
                    if setting.editable {
                        Button { Task { await model.setSetting(setting.key, nil, agent: setting.agent) } } label: {
                            Image(systemName: "minus.circle").setupText(13, .regular, C.textTertiary)
                        }
                        .buttonStyle(.plain).help("Remove this key").accessibilityLabel("Remove \(setting.key)")
                        .disabled(model.running)
                    } else {
                        Button("Edit File", action: editFile).buttonStyle(.dashSmall)
                    }
                }
                .frame(width: 66, alignment: .trailing)
            }
            if ManagePlanner.loosensSafety(setting.key) {
                Label("This key can let the agent act with fewer checks.", systemImage: "exclamationmark.shield")
                    .setupText(11, .regular, DashColor.warning)
            }
        }
        .padding(.horizontal, S.l).padding(.vertical, S.m)
    }
}

struct SetupAddKey: View {
    let model: AgentSetupModel
    let agent: AgentID
    @State private var key = ""
    @State private var value = ""

    var body: some View {
        HStack(spacing: S.m) {
            TextField("New key", text: $key).setupField().frame(width: 170)
            TextField("Value", text: $value).setupField(mono: true)
            Button("Add Key") {
                Task {
                    await model.setSetting(key, value, agent: agent)
                    key = ""; value = ""
                }
            }
            .buttonStyle(.dashSmall).disabled(key.isEmpty || model.running)
            .frame(width: 66, alignment: .trailing)
        }
        .padding(.horizontal, S.l).padding(.vertical, S.m)
    }
}
