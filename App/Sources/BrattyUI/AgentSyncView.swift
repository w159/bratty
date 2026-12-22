import AppKit
import BrattyAgents
import Observation
import SwiftUI

// Sync MCP servers and skills between agents. Preview shows every step and every gap; nothing is
// run or written before Apply is confirmed.

@MainActor
@Observable
final class AgentSyncModel {
    var source: AgentID = .claude {
        didSet {
            guard source != oldValue else { return }
            targets.remove(source)
            chosen = []
            reload()
        }
    }
    var targets: Set<AgentID> = [] { didSet { discard() } }
    var chosen: Set<SyncChoice> = [] { didSet { discard() } }
    var settingKey = "" { didSet { discard() } }
    var settingValue = "" { didSet { discard() } }
    var settingReset = false { didSet { discard() } }
    /// Off: nothing that differs in a target is touched.
    var replaceExisting = false { didSet { discard() } }
    var hooks: [HookEntry] = []
    var inventory = AgentInventory(agent: .claude)
    var plan: SyncPlan?
    var outcome: SyncOutcome?
    var confirming = false
    var confirmingOutside = false
    var running: Bool { AgentActivity.shared.running }

    @ObservationIgnored private let environment: [String: String]
    @ObservationIgnored private let applier: SyncApplier
    private var roots: AgentRoots { AgentRoots(environment: environment) }

    init(environment: [String: String] = ProcessInfo.processInfo.environment, applier: SyncApplier? = nil) {
        self.environment = environment
        self.applier = applier ?? SyncApplier(environment: environment)
    }

    /// A preview no longer describes a changed selection.
    private func discard() {
        plan = nil
        outcome = nil
    }

    func reload() {
        discard()
        inventory = AgentScanner.scan(source, roots: roots)
        hooks = ManagePlanner.hooks(source, roots: roots).filter { $0.isCommand && !$0.isBratty }
    }

    /// After any Apply: reads the source again. An applied preview keeps its report; another one is stale.
    func reloadFiles() {
        let (shown, report) = (plan, outcome)
        inventory = AgentScanner.scan(source, roots: roots)
        let now = ManagePlanner.hooks(source, roots: roots).filter { $0.isCommand && !$0.isBratty }
        if now != hooks {
            hooks = now
            // A hook is chosen by position, which may now be another one's.
            chosen = chosen.filter { if case .hook = $0 { false } else { true } }
        }
        (plan, outcome) = report == nil ? (nil, nil) : (shown, report)
    }

    /// What can be picked from the source; settings are typed instead.
    func offered(_ kind: ItemKind) -> [(name: String, choice: SyncChoice)] {
        if kind == .hook {
            return hooks.map { ($0.event + ($0.matcher.map { " [\($0)]" } ?? "") + ": " + $0.command, .hook($0.id)) }
        }
        let names = Array(Set(inventory.items(kind).map(\.name))).sorted()
        return names.compactMap { n in
            switch kind {
            case .mcp: return (n, .mcp(n))
            case .skill: return (n, .skill(n))
            case .plugin: return (n, .plugin(n))
            case .agent: return (n, .agent(n))
            case .hook, .settings: return nil
            }
        }
    }

    private var choices: [SyncChoice] {
        var all = Array(chosen)
        let key = settingKey.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty { all.append(.setting(key: key, value: settingReset ? nil : settingValue)) }
        return all
    }

    private var orderedTargets: [AgentID] { AgentID.allCases.filter(targets.contains) }

    var canPreview: Bool { !targets.isEmpty && !choices.isEmpty && !running }

    var canRemove: Bool {
        !running && chosen.contains { if case .skill = $0 { true } else { false } }
    }

    var canApply: Bool {
        !running && outcome == nil && plan?.steps.contains { if case .openFile = $0.kind { false } else { true } } == true
    }

    func preview() {
        outcome = nil
        plan = SyncPlanner.plan(source: source, targets: orderedTargets, choices: choices, replace: replaceExisting,
                                roots: roots)
    }

    /// Preview of moving the chosen skills of the source to the Trash.
    func previewRemoval() {
        outcome = nil
        let names = chosen.compactMap { if case let .skill(n) = $0 { n } else { nil } }
        plan = SyncPlanner.removal(of: names, from: source, roots: roots)
    }

    /// Real paths of the previewed edits that leave the agent's folder.
    var outsidePaths: [String] { plan?.steps.compactMap { $0.outsideRoot ? $0.realPath : nil } ?? [] }

    /// `allowOutside`: the second confirmation, which names those paths, was given.
    func apply(allowOutside: Bool = false) async {
        guard canApply, let plan else { return }
        if !allowOutside && !outsidePaths.isEmpty {
            confirmingOutside = true
            return
        }
        AgentActivity.shared.running = true
        let result = await applier.apply(plan, allowOutside: allowOutside)
        AgentActivity.shared.running = false
        outcome = result
        reloadFiles()
        NotificationCenter.default.post(name: AgentManagerModel.changed, object: nil)
    }

    var report: String? {
        guard let outcome else { return nil }
        var lines: [String] = []
        if let failure = outcome.failure { lines.append("Stopped at:\n" + failure) }
        lines.append(outcome.done.isEmpty ? "Nothing was done." : "Done:\n" + outcome.done.joined(separator: "\n"))
        if !outcome.notRun.isEmpty { lines.append("Not run:\n" + outcome.notRun.joined(separator: "\n")) }
        return lines.joined(separator: "\n\n")
    }
}

struct AgentSyncView: View {
    @State private var model: AgentSyncModel

    @MainActor
    init() { _model = State(initialValue: AgentSyncModel()) }

    @MainActor
    init(model: AgentSyncModel) { _model = State(initialValue: model) }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 8) {
            Text("Copy several things from one agent to others at once.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Picker("From", selection: $model.source) {
                ForEach(AgentID.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack {
                Text("To")
                ForEach(AgentID.allCases.filter { $0 != model.source }) { agent in
                    Toggle(agent.rawValue, isOn: member(agent, of: $model.targets))
                }
                Spacer()
                Button("Refresh") { model.reload(); AgentTools.refresh(again: true) }
            }
            List {
                ForEach([ItemKind.mcp, .skill, .plugin, .agent, .hook]) { kind in
                    Section(kind.title) {
                        ForEach(model.offered(kind), id: \.choice) { item in
                            Toggle(item.name, isOn: member(item.choice, of: $model.chosen))
                        }
                    }
                }
            }
            HStack {
                TextField("Settings key (optional)", text: $model.settingKey)
                TextField("Value", text: $model.settingValue).disabled(model.settingReset)
                Toggle("Reset", isOn: $model.settingReset)
            }
            .textFieldStyle(.roundedBorder)
            Toggle("Replace existing (old skills and agents go to the Trash)", isOn: $model.replaceExisting)
            HStack {
                Button("Preview") { model.preview() }.disabled(!model.canPreview)
                Button("Preview skill removal") { model.previewRemoval() }.disabled(!model.canRemove)
                Spacer()
                Button("Apply...") { model.confirming = true }.disabled(!model.canApply)
            }
            if model.running { ProgressView("Running...").controlSize(.small) }
            if let plan = model.plan { previewList(plan) }
        }
        .padding(12)
        .disabled(model.running)
        .onAppear { model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: AgentManagerModel.changed)) { _ in model.reloadFiles() }
        .alert("Run these steps?", isPresented: $model.confirming) {
            Button("Run") { Task { await model.apply() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The steps in the preview run one by one and stop at the first failure.")
        }
        // On a view of its own: two alerts on one view hide each other.
        .background {
            Color.clear.alert("Write outside the agent's folder?", isPresented: $model.confirmingOutside) {
                Button("Write") { Task { await model.apply(allowOutside: true) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("These are links that lead elsewhere. The real files are:\n"
                    + model.outsidePaths.joined(separator: "\n"))
            }
        }
    }

    private func previewList(_ plan: SyncPlan) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if let report = model.report { Text(report) }
                Text("Steps (\(plan.steps.count))").font(.headline)
                ForEach(plan.steps) { step in
                    HStack(alignment: .top) {
                        Text(step.summary).font(.system(size: 11, design: .monospaced))
                        Spacer()
                        if case let .openFile(path) = step.kind {
                            Button("Open File") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                                .controlSize(.small)
                        }
                    }
                }
                if !plan.gaps.isEmpty {
                    Text("Not carried over, or for you to do").font(.headline)
                    ForEach(plan.gaps, id: \.self) { Text($0).font(.system(size: 11)) }
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 140)
    }

    private func member<T: Hashable>(_ value: T, of set: Binding<Set<T>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(value) },
                set: { if $0 { set.wrappedValue.insert(value) } else { set.wrappedValue.remove(value) } })
    }
}
