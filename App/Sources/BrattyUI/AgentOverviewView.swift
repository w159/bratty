import BrattyAgents
import SwiftUI

// The top of Settings > Agents: every agent side by side. A copy or a replacement goes through the
// same preview and applier as every other change.

struct AgentOverviewView: View {
    @State private var model: AgentManagerModel

    @MainActor
    init(model: AgentManagerModel? = nil) {
        _model = State(initialValue: model ?? AgentManagerModel())
    }

    private static let kinds: [(ItemKind, String)] =
        [(.mcp, "MCP"), (.skill, "Skill"), (.agent, "Agent"), (.hook, "Hook"), (.plugin, "Plugin")]
    private let column: CGFloat = 66

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 6) {
            Text("What each agent has, side by side. Env and header values are not compared.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack {
                Picker("Kind", selection: $model.kindFilter) {
                    Text("All").tag(ItemKind?.none)
                    ForEach(Self.kinds, id: \.0) { Text($0.1).tag(ItemKind?.some($0.0)) }
                }
                .labelsHidden()
                .fixedSize()
                Toggle("Only differences", isOn: $model.onlyDifferences)
                Spacer()
                Button("Refresh") { model.reloadOverview() }
            }
            HStack(spacing: 4) {
                Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                ForEach(AgentID.allCases) { Text($0.rawValue).frame(width: column) }
                Color.clear.frame(width: 44, height: 1)
            }
            .font(.system(size: 11, weight: .semibold))
            ScrollView {
                if model.overview.rows.isEmpty {
                    VStack(spacing: 8) {
                        BrattyMark().frame(width: 40)
                        Text("No agents found.").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
                }
                LazyVStack(spacing: 4) {
                    ForEach(model.overviewRows) { row($0) }
                }
            }
            .frame(height: 200)
            ForEach(model.overview.issues) { issue in
                Text("\(issue.path): \(issue.message)").font(.system(size: 11)).foregroundStyle(.red)
            }
            Text("Plugins do not convert between agents. pi reads mcp.json with its built-in MCP support. Bratty's own hooks are not listed.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if model.running { ProgressView("Running...").controlSize(.small) }
            if let result = model.result {
                ScrollView {
                    Text(result).font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 70)
                Button("Dismiss output") { model.result = nil }
            }
        }
        .disabled(model.running)
        .onAppear { model.reloadOverview() }
        .onReceive(NotificationCenter.default.publisher(for: AgentManagerModel.changed)) { _ in model.reloadOverview() }
        .sheet(isPresented: Binding(get: { model.plan != nil }, set: { if !$0 { model.plan = nil } })) {
            if let plan = model.plan { AgentPreviewSheet(model: model, plan: plan) }
        }
    }

    private func row(_ row: OverviewRow) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                Text(row.name).lineLimit(1).truncationMode(.middle).help(row.name)
                Text(Self.kinds.first { $0.0 == row.kind }?.1 ?? "").font(.system(size: 9)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(AgentID.allCases) { agent in
                cell(row, agent).frame(width: column)
            }
            Group {
                if row.copies.isEmpty && row.replacements.isEmpty {
                    Color.clear.frame(height: 1)
                } else {
                    Menu("...") {
                        ForEach(row.copies, id: \.self) { move in
                            Button("Copy to \(move.to.rawValue) (from \(move.from.rawValue))...") { model.transfer(row, move) }
                        }
                        ForEach(row.replacements, id: \.self) { move in
                            Button("Replace in \(move.to.rawValue) with the one of \(move.from.rawValue)...") {
                                model.transfer(row, move)
                            }
                        }
                    }
                    .menuIndicator(.hidden)
                    .controlSize(.small)
                    .disabled(model.running)
                }
            }
            .frame(width: 44)
        }
        .font(.system(size: 11))
    }

    private func cell(_ row: OverviewRow, _ agent: AgentID) -> some View {
        let state = row.cells[agent] ?? .notPossible
        let text: String
        switch state {
        case .present: text = "present"
        case .missing: text = "missing"
        case .differs: text = "differs"
        case .notPossible: text = "not possible"
        }
        let osprey = row.osprey.contains(agent)
        return Text(osprey ? text + "*" : text)
            .font(.system(size: 10))
            .foregroundStyle(state == .differs ? Color.orange : state == .present ? Color.primary : Color.secondary)
            .help(osprey ? "Managed by osprey, change it there" : "")
    }
}
