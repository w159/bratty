import AppKit
import BrattyTokens
import BrattyWorkspace
import Observation
import SwiftUI

private typealias T = BrattyTokens

/// What a row's actions work on.
public enum TerminalTarget: Hashable, Sendable {
    public enum Level: String, Sendable { case session, window, pane }
    case pane(String)
    /// `id` is tmux's own ($1, @2, %3). `ssh` nil: the server behind `socket` on this Mac.
    case tmux(Level, id: String, socket: String, ssh: SSHDestination?)
    case process(pid: Int32, started: Date)
}

/// One row of everything running for a workspace.
public struct TerminalNode: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable {
        case pane, tmuxSession, tmuxWindow, tmuxPane, subagent, shell, server, process
        /// A section heading and a calm explanation: no actions.
        case group, note
        var symbol: String {
            switch self {
            case .pane: "terminal"
            case .tmuxSession: "rectangle.stack"
            case .tmuxWindow: "macwindow"
            case .tmuxPane: "rectangle.split.2x1"
            case .subagent: "person.2"
            case .shell: "gearshape"
            case .server: "network"
            case .process: "cpu"
            case .group, .note: ""
            }
        }
    }
    public let id: String
    public var kind: Kind
    public var title: String
    public var state: String
    public var since: Date?
    public var cpu: Double?
    public var memory: Int?
    public var port: Int?
    public var target: TerminalTarget?
    public var children: [TerminalNode]

    public init(id: String, kind: Kind, title: String, state: String = "", since: Date? = nil,
                cpu: Double? = nil, memory: Int? = nil, port: Int? = nil, target: TerminalTarget? = nil,
                children: [TerminalNode] = []) {
        (self.id, self.kind, self.title, self.state, self.since) = (id, kind, title, state, since)
        (self.cpu, self.memory, self.port, self.target, self.children) = (cpu, memory, port, target, children)
    }
}

public enum TerminalAction: Sendable { case goTo, openInPane, rename, end }

/// The tmux part of the tree, and the tmux commands its rows run.
public enum TerminalTmux {
    /// Sessions, their windows, and the panes of a window that has more than one.
    public static func nodes(_ panes: [TmuxPaneInfo], socket: String, ssh: SSHDestination?) -> [TerminalNode] {
        let host = ssh?.destination ?? ""
        func number(_ id: String) -> Int { Int(id.dropFirst()) ?? 0 }
        func node(_ level: TerminalTarget.Level, _ id: String, _ title: String, _ state: String,
                  _ children: [TerminalNode] = []) -> TerminalNode {
            TerminalNode(id: "tmux/\(host)/\(socket)/\(id)",
                         kind: level == .session ? .tmuxSession : level == .window ? .tmuxWindow : .tmuxPane,
                         title: title, state: state, target: .tmux(level, id: id, socket: socket, ssh: ssh),
                         children: children)
        }
        func state(_ p: TmuxPaneInfo) -> String {
            p.dead ? "Exited\(p.exitStatus.map { " \($0)" } ?? "")" : p.command
        }
        return Dictionary(grouping: panes, by: \.session).sorted { number($0.key) < number($1.key) }.map { session, all in
            let windows = Dictionary(grouping: all, by: \.window).sorted { number($0.key) < number($1.key) }.map { window, list in
                node(.window, window, list[0].windowName, list.count == 1 ? state(list[0]) : "\(list.count) panes",
                     list.count == 1 ? [] : list.sorted { number($0.pane) < number($1.pane) }.map {
                         node(.pane, $0.pane, $0.command, $0.dead ? state($0) : $0.title == $0.command ? "" : $0.title)
                     })
            }
            return node(.session, session, all[0].sessionName, all[0].attached > 0 ? "Attached" : "Detached", windows)
        }
    }

    /// The arguments after `tmux` for an action; nil: not offered for this level.
    public static func arguments(_ action: TerminalAction, _ level: TerminalTarget.Level, id: String,
                                 name: String? = nil) -> [String]? {
        switch action {
        case .openInPane: ["attach", "-t", id]
        case .end: ["kill-\(level.rawValue)", "-t", id]
        case .rename: level == .pane ? nil : name.map { ["rename-\(level.rawValue)", "-t", id, "--", TmuxStatus.clean($0)] }
        case .goTo: nil
        }
    }

    /// ssh arguments that run `remote` there with the options of the pane's own ssh. `tty`: to attach.
    /// A background call never prompts and never forwards anything.
    public static func ssh(_ destination: SSHDestination, _ remote: [String], tty: Bool) -> [String] {
        let quiet = ["BatchMode=yes", "ConnectTimeout=5", "ForwardAgent=no", "ForwardX11=no", "ClearAllForwardings=yes",
                     "PermitLocalCommand=no"]
        let line = (["tmux", "-u"] + remote).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return (tty ? ["-t"] : quiet.flatMap { ["-o", $0] }) + destination.options
            + ["--", destination.destination, line.joined(separator: " ")]
    }
}

@MainActor @Observable public final class TerminalsModel {
    public var state: InspectorState = .noSession
    public var roots: [TerminalNode] = []
    /// What can be done with a row; an action not listed is not offered.
    @ObservationIgnored public var actions: (TerminalNode) -> [TerminalAction] = TerminalsModel.standard
    @ObservationIgnored public var perform: (TerminalAction, TerminalNode, String?) -> Void = { _, _, _ in }
    public init() {}

    public static func standard(_ node: TerminalNode) -> [TerminalAction] {
        switch node.target {
        case .pane: node.kind == .pane ? [.goTo, .end] : [.goTo]
        case .tmux(let level, _, _, _): level == .pane ? [.openInPane, .end] : [.openInPane, .rename, .end]
        case .process: [.end]
        case nil: []
        }
    }
}

public struct TerminalsView: View {
    let model: TerminalsModel
    @State private var closed: Set<String> = []
    @State private var ending: TerminalNode?
    @State private var renaming: TerminalNode?
    @State private var name = ""
    @State private var hovered: String?

    public init(model: TerminalsModel) { self.model = model }

    /// The tree as rows with their depth, closed branches left out.
    public static func flatten(_ roots: [TerminalNode], closed: Set<String>, depth: Int = 0) -> [(TerminalNode, Int)] {
        var out: [(TerminalNode, Int)] = []
        for node in roots {
            out.append((node, depth))
            if !closed.contains(node.id) { out += flatten(node.children, closed: closed, depth: depth + 1) }
        }
        return out
    }

    public var body: some View {
        if model.state != .ready {
            InspectorStateView(state: model.state)
        } else if model.roots.isEmpty {
            InspectorNote("Nothing is running in this workspace.").padding(T.Spacing.l)
                .frame(maxHeight: .infinity, alignment: .top)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Self.flatten(model.roots, closed: closed), id: \.0.id) { node, depth in
                        switch node.kind {
                        case .group: heading(node, first: node.id == model.roots.first?.id)
                        case .note:
                            InspectorNote(node.title).padding(.horizontal, T.Spacing.l).padding(.vertical, T.Spacing.s)
                        default: row(node, depth: max(0, depth - 1))
                        }
                    }
                }
                .padding(.vertical, T.Spacing.s)
            }
            .confirmationDialog("End \(ending?.title ?? "")?",
                                isPresented: Binding(get: { ending != nil }, set: { if !$0 { ending = nil } }),
                                presenting: ending) { node in
                Button("End", role: .destructive) { model.perform(.end, node, nil) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Whatever is running in it stops.") }
            .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                   presenting: renaming) { node in
                TextField("Name", text: $name)
                Button("Rename") { model.perform(.rename, node, name) }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func heading(_ node: TerminalNode, first: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !first { Rectangle().fill(T.Colors.border.color).frame(height: 1).padding(.top, T.Spacing.m) }
            Text(node.title).font(T.Typography.rowMeta.font).foregroundStyle(T.Colors.textSecondary.color)
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, T.Spacing.l)
                .frame(height: 28)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ node: TerminalNode, depth: Int) -> some View {
        let actions = model.actions(node)
        return HStack(spacing: T.Spacing.m) {
            Button {
                if closed.remove(node.id) == nil { closed.insert(node.id) }
            } label: {
                Image(systemName: closed.contains(node.id) ? "chevron.right" : "chevron.down")
                    .font(T.Typography.rowMeta.font).frame(width: 12, height: 20)
                    .foregroundStyle(T.Colors.textSecondary.color)
            }
            .buttonStyle(.plain)
            .opacity(node.children.isEmpty ? 0 : 1)
            .disabled(node.children.isEmpty)
            .accessibilityLabel(closed.contains(node.id) ? "Expand" : "Collapse")
            Image(systemName: node.kind.symbol).font(T.Typography.body.font).frame(width: 16)
                .foregroundStyle(T.Colors.textSecondary.color)
            Text(node.title).font(T.Typography.body.font).foregroundStyle(T.Colors.textPrimary.color)
                .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                .help(node.title)
            Spacer(minLength: T.Spacing.s)
            // As many facts as the row has room for; the name comes first.
            ViewThatFits(in: .horizontal) {
                Text(Self.facts(node)).fixedSize()
                Text(Self.facts(node).components(separatedBy: "  ")[0]).fixedSize()
                Color.clear.frame(width: 0, height: 1)
            }
            .font(T.Typography.rowMeta.font).monospacedDigit().foregroundStyle(T.Colors.textSecondary.color)
            if let port = node.port {
                Button(":\(String(port))") {
                    if let url = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(.plain).font(T.Typography.rowMeta.font).foregroundStyle(T.Colors.accent.color)
                .fixedSize().help("Open in the browser")
            }
            if actions.isEmpty {
                Color.clear.frame(width: 20, height: 1)
            } else {
                Menu { menu(node, actions) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .foregroundStyle(T.Colors.textSecondary.color)
                    .frame(width: 20)
                    .accessibilityLabel("Actions for \(node.title)")
            }
        }
        .padding(.leading, T.Spacing.m + CGFloat(depth) * T.Spacing.xl)
        .padding(.trailing, T.Spacing.m)
        .frame(height: 28)
        .background(hovered == node.id ? T.Colors.elevatedBackground.color : .clear,
                    in: RoundedRectangle(cornerRadius: T.Radius.row))
        .padding(.horizontal, T.Spacing.s)
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? node.id : hovered == node.id ? nil : hovered }
        .onTapGesture(count: 2) {
            if let first = actions.first, first == .goTo || first == .openInPane { model.perform(first, node, nil) }
        }
        .contextMenu { menu(node, actions) }
    }

    @ViewBuilder private func menu(_ node: TerminalNode, _ actions: [TerminalAction]) -> some View {
        if actions.contains(.goTo) { Button("Go to") { model.perform(.goTo, node, nil) } }
        if actions.contains(.openInPane) { Button("Open in a Pane") { model.perform(.openInPane, node, nil) } }
        if actions.contains(.rename) {
            Button("Rename...") {
                name = node.title
                renaming = node
            }
        }
        if let port = node.port {
            Button("Open localhost:\(String(port)) in the Browser") {
                if let url = URL(string: "http://localhost:\(port)") { NSWorkspace.shared.open(url) }
            }
        }
        if actions.contains(.end) { Button("End...", role: .destructive) { ending = node } }
    }

    public static func facts(_ n: TerminalNode) -> String {
        [n.state,
         n.since.map { InspectorFormat.duration(max(0, -$0.timeIntervalSinceNow).rounded()) } ?? "",
         n.cpu.map { $0 >= 1 ? String(format: "%.0f%%", $0) : "" } ?? "",
         n.memory.map(InspectorFormat.bytes) ?? ""]
            .filter { !$0.isEmpty }.joined(separator: "  ")
    }
}
