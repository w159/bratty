import AppKit
import BrattyAgents
import Observation
import SwiftUI

// Settings > Agents: what each coding agent has at user level. Changes go through the agent's own
// CLI or an in-place file edit, only after a preview is confirmed. osprey-managed items are read-only.

/// One flag for the overview, the manager and Sync: while one of them changes files, none starts.
@MainActor
@Observable
final class AgentActivity {
    static let shared = AgentActivity()
    var running = false
}

@MainActor
@Observable
final class AgentManagerModel {
    struct Pending: Equatable {
        let argv: [String]
        var display: String { AgentCommand.display(argv) }
    }

    /// What the sheet asks for before a preview.
    enum Form: Equatable {
        case editMCP(String), installPlugin, setting, newAgent, addHook, addMarketplace, removeMarketplace
    }

    /// Posted after something was run or written, so the other lists read the files again.
    static let changed = Notification.Name("brattyAgentFilesChanged")

    var overview = AgentOverview()
    var kindFilter: ItemKind?
    var onlyDifferences = false
    var overviewRows: [OverviewRow] {
        overview.rows.filter { (kindFilter == nil || $0.kind == kindFilter) && (!onlyDifferences || $0.hasDifference) }
    }
    /// pi's package buttons are off without pi.
    var piMissing = false

    var agent: AgentID = .claude {
        didSet {
            guard agent != oldValue else { return }
            pending = nil
            form = nil
            plan = nil
            result = nil
            error = nil
            reload()
        }
    }
    var search = ""
    var inventory = AgentInventory(agent: .claude)
    var pending: Pending?
    var result: String?
    var error: String?
    var running: Bool { AgentActivity.shared.running }
    var adding = false
    var newName = ""
    var newTarget = ""
    var form: Form?
    var fieldName = ""
    var fieldText = ""
    var fieldBody = ""
    var removing = false
    var plan: SyncPlan?
    var confirmingOutside = false
    var hooks: [HookEntry] = []

    @ObservationIgnored private let environment: [String: String]
    @ObservationIgnored private let applier: SyncApplier
    @ObservationIgnored private let reprobe: @MainActor () -> Void
    private var roots: AgentRoots { AgentRoots(environment: environment) }

    init(environment: [String: String] = ProcessInfo.processInfo.environment, applier: SyncApplier? = nil,
         reprobe: @escaping @MainActor () -> Void = { AgentTools.refresh(again: true) }) {
        self.environment = environment
        self.applier = applier ?? SyncApplier(environment: environment)
        self.reprobe = reprobe
    }

    /// Reads the files again and asks the shell which agents it finds now.
    func refresh() {
        reload()
        reprobe()
    }

    func reload() {
        inventory = AgentScanner.scan(agent, roots: roots)
        hooks = ManagePlanner.hooks(agent, roots: roots)
        piMissing = AgentRunner.find("pi", environment) == nil
    }

    func reloadOverview() { overview = AgentOverview.read(roots: roots) }

    func transfer(_ row: OverviewRow, _ move: OverviewRow.Move) {
        preview(AgentOverview.transfer(row, move, roots: roots))
    }

    func refreshMarketplaces() { preview(ManagePlanner.marketplace(.refresh, "", agent: agent, roots: roots)) }

    /// The CLI's own list; it changes nothing.
    func listMarketplaces() async {
        guard !running, let argv = ManagePlanner.marketplaceList(agent) else { return }
        await confirm(Pending(argv: argv))
    }

    var extensionFolder: String? {
        ManagePlanner.extensionDir(agent, roots).flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
    }

    func items(_ kind: ItemKind) -> [AgentItem] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let all = inventory.items(kind)
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.path.localizedCaseInsensitiveContains(q) }
    }

    func badges(_ item: AgentItem) -> [String] {
        var b: [String] = []
        if item.enabled == false { b.append("disabled") }
        if item.isSymlink { b.append("symlink") }
        if item.managedByOsprey { b.append("managed by osprey") }
        return b
    }

    private var mcpFile: String { roots.mcpFile(agent) ?? roots.home + "/.\(agent.rawValue)/agent/mcp.json" }

    var canAdd: Bool { !AgentScanner.location(of: mcpFile, roots: roots).osprey }

    func canRemove(_ item: AgentItem) -> Bool {
        item.kind == .mcp && !item.managedByOsprey && item.path == mcpFile
    }

    /// Extension files are not the CLI's plugins: only entries with an on/off state.
    func canToggle(_ item: AgentItem) -> Bool {
        item.kind == .plugin && !item.managedByOsprey && item.enabled != nil && (item.agent == .claude || item.agent == .omp)
            // settings.local.json is not what `--scope user` writes.
            && !item.path.hasSuffix("/settings.local.json")
    }

    /// Installed by the plugin CLI (not an extension file).
    func isCLIPlugin(_ item: AgentItem) -> Bool {
        guard item.kind == .plugin, !item.managedByOsprey, !item.path.hasSuffix("/settings.local.json") else { return false }
        switch item.agent {
        case .claude, .codex: return true
        case .omp: return item.path.contains("/.omp/plugins/")
        // A package of settings.json; extension files are not pi's packages.
        case .pi: return item.path.hasSuffix("/.pi/agent/settings.json")
        }
    }

    // MARK: Previews

    /// Shows a plan; nothing is written until `apply`.
    func preview(_ new: SyncPlan) {
        pending = nil
        form = nil
        error = nil
        result = nil
        plan = new
    }

    func open(_ new: Form) {
        error = nil
        removing = false
        fieldName = ""
        fieldText = ""
        fieldBody = ""
        if case let .editMCP(server) = new { fieldText = ManagePlanner.mcpTarget(server, agent: agent, roots: roots) }
        if new == .addHook { fieldName = ManagePlanner.hookEvents(agent).first ?? "" }
        form = new
    }

    func submit() {
        let name = fieldName.trimmingCharacters(in: .whitespaces)
        switch form {
        case let .editMCP(server):
            preview(ManagePlanner.editMCP(server, target: fieldText, agent: agent, roots: roots))
        case .installPlugin:
            preview(ManagePlanner.plugin(.install, name, agent: agent, roots: roots, environment: environment))
        case .setting:
            preview(ManagePlanner.setting(name, value: removing ? nil : fieldText, agent: agent, roots: roots))
        case .newAgent:
            preview(ManagePlanner.newAgent(name, description: fieldText, prompt: fieldBody, agent: agent, roots: roots))
        case .addHook:
            preview(ManagePlanner.addHook(event: name, matcher: fieldText, command: fieldBody, agent: agent, roots: roots))
        case .addMarketplace:
            preview(ManagePlanner.marketplace(.add, name, agent: agent, roots: roots))
        case .removeMarketplace:
            preview(ManagePlanner.marketplace(.remove, name, agent: agent, roots: roots))
        case nil:
            break
        }
    }

    func plugin(_ action: PluginAction, _ name: String) {
        preview(ManagePlanner.plugin(action, name, agent: agent, roots: roots, environment: environment))
    }

    func remove(_ item: AgentItem) {
        switch item.kind {
        case .mcp: preview(ManagePlanner.removeMCP(item.name, agent: agent, roots: roots))
        case .agent: preview(ManagePlanner.removeAgent(item.path, agent: agent, roots: roots))
        case .skill: preview(SyncPlanner.removal(of: [item.name], from: agent, roots: roots))
        default: break
        }
    }

    func copyAgent(_ item: AgentItem, to: AgentID) {
        preview(ManagePlanner.copyAgent(item.path, from: item.agent, to: to, roots: roots))
    }

    /// `name`: the skill being updated; the chosen folder must carry the same name.
    func addSkill(from folder: String, updating name: String? = nil) {
        if let name, (folder as NSString).lastPathComponent != name {
            error = "Choose a folder named \(name)."
            return
        }
        preview(ManagePlanner.addSkill(from: folder, agent: agent, roots: roots))
    }

    func removeHook(_ entry: HookEntry) { preview(ManagePlanner.removeHook(entry, roots: roots)) }

    func copyHooks(_ entries: [HookEntry], to: AgentID) { preview(ManagePlanner.copyHooks(entries, to: to, roots: roots)) }

    var canApply: Bool {
        !running && plan?.steps.contains { if case .openFile = $0.kind { false } else { true } } == true
    }

    var outsidePaths: [String] { plan?.steps.compactMap { $0.outsideRoot ? $0.realPath : nil } ?? [] }

    /// `allowOutside`: the second confirmation, which names those paths, was given.
    func apply(allowOutside: Bool = false) async {
        guard canApply, let plan else { return }
        if !allowOutside && !outsidePaths.isEmpty {
            confirmingOutside = true
            return
        }
        AgentActivity.shared.running = true
        let outcome = await applier.apply(plan, allowOutside: allowOutside)
        AgentActivity.shared.running = false
        self.plan = nil
        var lines: [String] = []
        if let failure = outcome.failure { lines.append("Stopped at:\n" + failure) }
        lines.append(outcome.done.isEmpty ? "Nothing was done." : "Done:\n" + outcome.done.joined(separator: "\n"))
        if !outcome.notRun.isEmpty { lines.append("Not run:\n" + outcome.notRun.joined(separator: "\n")) }
        result = lines.joined(separator: "\n\n")
        reload()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    /// Builds the command and asks for confirmation; nothing runs here.
    func request(_ action: AgentAction) {
        error = nil
        result = nil
        do { pending = Pending(argv: try AgentCommand.argv(action, agent: agent)) }
        catch { self.error = (error as? AgentCommandError)?.message ?? "Not possible" }
    }

    func requestAdd() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        let target = newTarget.trimmingCharacters(in: .whitespaces)
        let new = ManagePlanner.addMCP(name, target: target, agent: agent, roots: roots)
        // Refused: the form stays, with the reason.
        if new.steps.isEmpty {
            error = new.gaps.joined(separator: "\n")
            return
        }
        preview(new)
        adding = false
        newName = ""
        newTarget = ""
    }

    func confirm(_ command: Pending) async {
        guard !running else { return }
        pending = nil
        AgentActivity.shared.running = true
        let r = await AgentRunner.run(command.argv, environment: environment)
        AgentActivity.shared.running = false
        let status = r.status.map { "exit \($0)" } ?? "did not finish"
        result = "\(command.display)\n\(status)\n\(r.output)"
        reload()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

/// The preview of a plan, with Apply. Used by the manager and the overview.
struct AgentPreviewSheet: View {
    @Bindable var model: AgentManagerModel
    let plan: SyncPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Preview").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(plan.steps) { step in
                        HStack(alignment: .top) {
                            Text(step.summary).font(.system(size: 11, design: .monospaced))
                            Spacer()
                            if case let .openFile(path) = step.kind {
                                Button("Open File") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                                    .controlSize(.small).disabled(model.running)
                            }
                        }
                    }
                    ForEach(plan.gaps, id: \.self) { Text($0).font(.system(size: 11)) }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 260)
            HStack {
                Spacer()
                Button("Close") { model.plan = nil }.keyboardShortcut(.cancelAction).disabled(model.running)
                Button("Apply") { Task { await model.apply() } }.disabled(!model.canApply)
            }
        }
        .padding(16)
        .frame(width: 520)
        .interactiveDismissDisabled(model.running)
        .alert("Write outside the agent's folder?", isPresented: $model.confirmingOutside) {
            Button("Write") { Task { await model.apply(allowOutside: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("These are links that lead elsewhere. The real files are:\n"
                + model.outsidePaths.joined(separator: "\n"))
        }
    }
}

struct AgentManagerView: View {
    @State private var model: AgentManagerModel

    @MainActor
    init(model: AgentManagerModel? = nil) {
        _model = State(initialValue: model ?? AgentManagerModel())
    }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 8) {
            Text("One agent at a time: its settings, MCP servers, plugins, agents, skills and hooks.")
                .font(.system(size: 11)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            Picker("Agent", selection: $model.agent) {
                ForEach(AgentID.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            HStack {
                TextField("Search", text: $model.search).textFieldStyle(.roundedBorder)
                Button("Refresh") { model.refresh() }
                Menu("Add") {
                    Button("MCP server...") { model.error = nil; model.adding = true }.disabled(!model.canAdd)
                    Button(model.agent == .pi ? "Package..." : "Plugin...") { model.open(.installPlugin) }
                        .disabled(model.agent == .pi && model.piMissing)
                    Button("Custom agent...") { model.open(.newAgent) }
                    Button("Skill from folder...") { chooseSkill(nil) }
                    Button("Command hook...") { model.open(.addHook) }.disabled(ManagePlanner.noHooks(model.agent) != nil)
                }
                .fixedSize()
                .disabled(model.running)
                Button("Change setting...") { model.open(.setting) }.disabled(model.running)
                if ManagePlanner.marketplaceList(model.agent) != nil {
                    Menu("Marketplaces") {
                        Button("List") { Task { await model.listMarketplaces() } }
                        Button("Add...") { model.open(.addMarketplace) }
                        Button("Remove...") { model.open(.removeMarketplace) }
                        Button("Refresh all...") { model.refreshMarketplaces() }
                    }
                    .fixedSize()
                    .disabled(model.running)
                }
            }
            if model.agent == .pi && model.piMissing {
                Text("pi is not installed, so its package buttons are off.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if let error = model.error, !model.adding {
                Text(error).font(.system(size: 11)).foregroundStyle(.red)
            }
            List {
                if !model.inventory.issues.isEmpty {
                    Section("Errors") {
                        ForEach(model.inventory.issues) { issue in
                            Label("\(issue.path): \(issue.message)", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.red)
                        }
                    }
                }
                ForEach(ItemKind.allCases.filter { $0 != .hook }) { kind in
                    let items = model.items(kind)
                    Section("\(kind.title) (\(items.count))") {
                        ForEach(items) { row($0) }
                    }
                }
                Section("Hooks (\(model.hooks.count))") {
                    if let why = ManagePlanner.noHooks(model.agent) {
                        Text(why).font(.system(size: 11)).foregroundStyle(.secondary)
                        if let folder = model.extensionFolder {
                            Button("Open extensions folder") { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) }
                                .controlSize(.small)
                        }
                        ForEach(model.items(.hook)) { row($0) }
                    }
                    ForEach(model.hooks) { hookRow($0) }
                    if !model.hooks.isEmpty {
                        Button("Copy all to \(otherHookAgent.rawValue)...") { model.copyHooks(model.hooks, to: otherHookAgent) }
                            .controlSize(.small).disabled(model.running)
                    }
                }
            }
            if model.running { ProgressView("Running...").controlSize(.small) }
            if let result = model.result {
                ScrollView {
                    Text(result).font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 90)
                Button("Dismiss output") { model.result = nil }
            }
        }
        .padding(12)
        .disabled(model.running)
        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AgentManagerModel.changed)) { _ in model.reload() }
        .sheet(isPresented: $model.adding) { addSheet }
        // On a view of its own: two sheets on one view hide each other.
        .background {
            Color.clear.sheet(isPresented: Binding(get: { model.form != nil || model.plan != nil },
                                                   set: { if !$0 { model.form = nil; model.plan = nil } })) {
                if let plan = model.plan { AgentPreviewSheet(model: model, plan: plan) } else { formSheet }
            }
        }
        .alert("Run this command?", isPresented: Binding(get: { model.pending != nil }, set: { if !$0 { model.pending = nil } }),
               presenting: model.pending) { command in
            Button("Run") { Task { await model.confirm(command) } }
            Button("Cancel", role: .cancel) {}
        } message: { command in
            Text(command.display)
        }
    }

    private func row(_ item: AgentItem) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(item.name)
                    ForEach(model.badges(item), id: \.self) { badge in
                        Text(badge).font(.system(size: 9))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                }
                Text(item.path).font(.system(size: 10)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                if !item.keys.isEmpty {
                    Text("keys: " + item.keys.joined(separator: ", ")).font(.system(size: 10))
                        .foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            if model.canToggle(item) {
                Button(item.enabled == false ? "Enable" : "Disable") {
                    model.request(.setPlugin(name: item.name, enabled: item.enabled == false))
                }
                .disabled(model.running)
            }
            if model.canRemove(item) {
                Button("Edit...") { model.open(.editMCP(item.name)) }.disabled(model.running)
                Button("Remove") { model.remove(item) }.disabled(model.running)
            }
            if model.isCLIPlugin(item) {
                // codex has no plugin update: the preview says so and offers the marketplace refresh.
                Button(item.agent == .pi ? "Update all" : item.agent == .codex ? "Update..." : "Update") {
                    model.plugin(.update, item.name)
                }
                .disabled(model.running || (item.agent == .pi && model.piMissing))
                Button(item.agent == .pi ? "Remove" : "Uninstall") { model.plugin(.uninstall, item.name) }
                    .disabled(model.running || (item.agent == .pi && model.piMissing))
            }
            if item.kind == .agent {
                Menu("Copy to") {
                    ForEach(AgentID.allCases.filter { $0 != item.agent }) { other in
                        Button(other.rawValue) { model.copyAgent(item, to: other) }
                    }
                }
                .fixedSize()
                if !item.managedByOsprey { Button("Remove") { model.remove(item) }.disabled(model.running) }
            }
            if item.kind == .skill, !item.managedByOsprey {
                Button("Update...") { chooseSkill(item.name) }.disabled(model.running)
                Button("Remove") { model.remove(item) }.disabled(model.running)
            }
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
            }
            Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
        }
        .controlSize(.small)
    }

    private var otherHookAgent: AgentID { model.agent == .claude ? .codex : .claude }

    private func hookRow(_ entry: HookEntry) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.event + (entry.matcher.map { " [\($0)]" } ?? "") + (entry.isBratty ? " (Bratty)" : ""))
                Text(entry.command).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle)
            }
            Spacer()
            if !entry.isBratty {
                Button("Copy to \(otherHookAgent.rawValue)") { model.copyHooks([entry], to: otherHookAgent) }
                Button("Remove") { model.removeHook(entry) }
            }
        }
        .controlSize(.small)
        .disabled(model.running)
    }

    private func chooseSkill(_ name: String?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = name.map { "Choose the new \($0) folder" } ?? "Choose a folder that holds SKILL.md"
        panel.prompt = "Preview"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.addSkill(from: url.path, updating: name)
    }

    private var formSheet: some View {
        @Bindable var model = model
        let agent = model.agent.rawValue
        return VStack(alignment: .leading, spacing: 10) {
            switch model.form {
            case let .editMCP(server):
                Text("Edit MCP server \(server) of \(agent)").font(.headline)
                TextField("Command line or http(s) URL", text: $model.fieldText)
                Text("Do not type secrets here.").font(.system(size: 11)).foregroundStyle(.secondary)
            case .installPlugin:
                Text("Install a \(model.agent == .pi ? "package" : "plugin") in \(agent)").font(.headline)
                TextField(model.agent == .pi ? "npm:, git:, URL or full path" : "Plugin, or plugin@marketplace",
                          text: $model.fieldName)
            case .addMarketplace:
                Text("Add a marketplace to \(agent)").font(.headline)
                TextField("owner/repo, URL or full path", text: $model.fieldName)
            case .removeMarketplace:
                Text("Remove a marketplace of \(agent)").font(.headline)
                TextField("Name, as List shows it", text: $model.fieldName)
            case .setting:
                Text("Change a setting of \(agent)").font(.headline)
                TextField("Top-level key", text: $model.fieldName)
                TextField("Value", text: $model.fieldText).disabled(model.removing)
                Toggle("Remove the key", isOn: $model.removing)
            case .newAgent:
                Text("New custom agent for \(agent)").font(.headline)
                TextField("Name", text: $model.fieldName)
                TextField("Description", text: $model.fieldText)
                Text("Prompt")
                TextEditor(text: $model.fieldBody).frame(height: 140).border(.quaternary)
            case .addHook:
                Text("Add a command hook to \(agent)").font(.headline)
                Picker("Event", selection: $model.fieldName) {
                    ForEach(ManagePlanner.hookEvents(model.agent), id: \.self) { Text($0).tag($0) }
                }
                TextField("Matcher (optional)", text: $model.fieldText)
                TextField("Command", text: $model.fieldBody)
                Text("A hook runs this command by itself, without asking, each time the event fires.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            case nil:
                EmptyView()
            }
            HStack {
                Spacer()
                Button("Cancel") { model.form = nil }.keyboardShortcut(.cancelAction)
                Button("Preview") { model.submit() }.keyboardShortcut(.defaultAction)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(16)
        .frame(width: 440)
    }

    private var addSheet: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 10) {
            Text("Add MCP server to \(model.agent.rawValue)").font(.headline)
            TextField("Name", text: $model.newName)
            TextField("Command line or http(s) URL", text: $model.newTarget)
            Text("Do not type secrets here: a command's arguments are visible to other processes.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if let error = model.error { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { model.adding = false }.keyboardShortcut(.cancelAction)
                Button("Preview") { model.requestAdd() }.keyboardShortcut(.defaultAction)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(16)
        .frame(width: 440)
    }
}
