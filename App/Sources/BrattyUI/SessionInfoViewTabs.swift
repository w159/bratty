import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

private func tokens(_ n: Int) -> String { "~\(InspectorFormat.compact(n)) tokens" }

struct SessionPrompt: View {
    let info: SessionInfo
    var body: some View {
        section("System prompt in effect", "sections", info.systemSections,
                "This agent does not record its system prompt.")
        section("Tools in effect", "tools", info.tools, "This agent does not record its tool list.")
        InspectorTitle(title: "Agent")
        InspectorKeyValues(rows: [
            InspectorPair(key: "Agent", value: info.agent),
            InspectorPair(key: "Model", value: info.model),
            InspectorPair(key: "Model provider", value: info.provider),
        ].filter { !$0.value.isEmpty })
    }

    @ViewBuilder
    private func section(_ title: String, _ noun: String, _ rows: [SessionInfo.Sized], _ missing: String) -> some View {
        if rows.isEmpty {
            InspectorTitle(title: title)
            InspectorNote(missing)
        } else {
            InspectorTitle(title: title,
                           trailing: "\(rows.count) \(noun), \(tokens(rows.reduce(0) { $0 + $1.tokens }))",
                           copy: rows.map { "## \($0.name)\n\($0.text)" }.joined(separator: "\n\n"))
            ForEach(rows) { row in
                InspectorDisclosure(title: row.name, trailing: tokens(row.tokens)) { InspectorCode(text: row.text) }
            }
        }
    }
}

struct SessionContext: View {
    let info: SessionInfo
    static let roles = ["System", "Tools in effect", "User", "Assistant", "Tool results"]

    var body: some View {
        var totals = [Int](repeating: 0, count: Self.roles.count)
        for m in info.messages { totals[Self.roles.firstIndex(of: m.role) ?? 3] += m.tokens }
        totals[1] += info.tools.reduce(0) { $0 + $1.tokens }
        let sum = max(totals.reduce(0, +), 1)
        return Group {
            InspectorTitle(title: "Context of the next request")
            if info.messages.isEmpty {
                InspectorNote("This agent does not record what is in its context.")
            } else {
                InspectorNote("Sizes are estimated from characters (about 4 a token); the last request's tokens are the provider's.")
                Canvas { g, size in
                    var x = 0.0
                    for (i, t) in totals.enumerated() {
                        let w = size.width * Double(t) / Double(sum)
                        g.fill(Path(CGRect(x: x, y: 0, width: w, height: size.height)), with: .color(inspectorSwatch(i)))
                        x += w
                    }
                }
                .frame(height: 22)
                .clipShape(RoundedRectangle(cornerRadius: T.Radius.control))
                .accessibilityLabel("Context by kind")
                InspectorStats(stats: Self.roles.indices.map {
                    InspectorStat(label: Self.roles[$0], value: tokens(totals[$0]), swatch: $0)
                })
                InspectorKeyValues(rows: [
                    InspectorPair(key: "Starts at", value: "The start, or the last compaction"),
                    InspectorPair(key: "Entries", value: "\(info.entries.count)"),
                    InspectorPair(key: "Messages", value: "\(info.messages.count)"),
                ])
            }

            InspectorTitle(title: "Last request")
            if let r = info.lastRequest {
                InspectorStats(stats: [
                    InspectorStat(label: "Started", value: r.started?.formatted(date: .abbreviated, time: .standard) ?? "-"),
                    InspectorStat(label: "Model", value: r.model),
                    InspectorStat(label: "Input", value: r.input.formatted()),
                    InspectorStat(label: "Cache read", value: r.cacheRead.formatted()),
                    InspectorStat(label: "Cache write", value: r.cacheWrite.formatted()),
                    InspectorStat(label: "Output", value: r.output.formatted()),
                ])
            } else {
                InspectorNote("This agent does not record its requests.")
            }

            if !info.messages.isEmpty {
                InspectorDisclosure(title: "Messages (\(info.messages.count))", mono: false, initiallyOpen: true) {
                    MessageTable(messages: info.messages)
                }
            }
        }
    }
}

/// Fixed columns instead of a Grid, so rows are built only when scrolled to.
struct MessageTable: View {
    let messages: [SessionInfo.Message]
    var body: some View {
        LazyVStack(spacing: 0) {
            row("#", "Role", "Tool", "Size", header: true)
            ForEach(messages.indices, id: \.self) { i in
                let m = messages[i]
                row("\(i + 1)", m.role, m.tool, tokens(m.tokens))
            }
        }
    }

    private func row(_ n: String, _ role: String, _ tool: String, _ size: String, header: Bool = false) -> some View {
        HStack(spacing: T.Spacing.m) {
            Text(n).frame(width: 34, alignment: .trailing)
            Text(role).frame(width: 82, alignment: .leading)
            Text(tool).frame(maxWidth: .infinity, alignment: .leading).truncationMode(.middle)
            Text(size).fixedSize()
        }
        .lineLimit(1)
        .monospacedDigit()
        .font(header ? T.Typography.rowMeta.font : T.Typography.body.font)
        .foregroundStyle(header ? T.Colors.textSecondary.color : T.Colors.textPrimary.color)
        .frame(height: 24)
        .overlay(alignment: .bottom) { Rectangle().fill(T.Colors.border.color).frame(height: 1) }
    }
}

struct SessionTasks: View {
    let info: SessionInfo
    var body: some View {
        InspectorTitle(title: "Live tasks", trailing: info.liveTasks.isEmpty ? nil : "\(info.liveTasks.count)")
        InspectorNote("What runs right now: tool calls, background shells and subagents.")
        if info.liveTasks.isEmpty { InspectorNote("No live tasks: nothing runs or waits.") }
        VStack(spacing: T.Spacing.m) { ForEach(info.liveTasks) { row($0) } }
        // Sections the agent has nothing for are left out.
        list("Background shells", info.shells)
        list("Subagents", info.subagents)
        list("To-do list", info.todos)
    }

    @ViewBuilder private func list(_ title: String, _ tasks: [SessionInfo.Task]) -> some View {
        if !tasks.isEmpty {
            InspectorTitle(title: title, trailing: "\(tasks.count)")
            VStack(spacing: T.Spacing.m) { ForEach(tasks) { row($0) } }
        }
    }

    private func row(_ task: SessionInfo.Task) -> some View {
        InspectorDisclosure(title: task.title, trailing: task.state.replacingOccurrences(of: "_", with: " "), mono: false) {
            InspectorNote(task.detail.isEmpty ? "Nothing more is recorded." : task.detail)
        }
    }
}

struct SessionData: View {
    let info: SessionInfo
    var load: ((String) async -> String)? = nil
    var body: some View {
        InspectorTitle(title: "Documents")
        if info.documents.isEmpty { InspectorNote("Nothing is recorded beside the entries.") }
        ForEach(info.documents) { record($0) }
        InspectorTitle(title: "Entries", trailing: info.entries.isEmpty ? nil : "\(info.entries.count)")
        if info.entries.isEmpty { InspectorNote("No entries yet.") }
        // Newest first, lazily: the page's LazyVStack builds only the rows in view.
        ForEach(info.entries.reversed()) { record($0) }
    }

    private func record(_ r: SessionInfo.Record) -> some View {
        InspectorDisclosure(title: r.title, trailing: r.kind) { EntryJSON(record: r, load: load) }
    }

    static func pretty(_ json: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed),
              let out = try? JSONSerialization.data(withJSONObject: object,
                                                    options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        else { return json }
        return String(decoding: out, as: UTF8.self)
    }
}

/// An entry's JSON, read the first time its row opens.
struct EntryJSON: View {
    let record: SessionInfo.Record
    let load: ((String) async -> String)?
    @State private var read: String?

    var body: some View {
        InspectorCode(text: SessionData.pretty(read ?? record.json))
            .task { if record.json.isEmpty, let load { read = await load(record.id) } }
    }
}
