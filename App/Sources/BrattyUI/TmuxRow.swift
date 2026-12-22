import AppKit
import BrattyTokens
import SwiftUI

// The sidebar's tmux line under a workspace row, its menu, and the menu entry for unowned sessions.
// `open` gets the shell line to run in a new split.

@MainActor
enum TmuxMenu {
    /// One item per session: session, command, title, last activity; Watch and Attach inside.
    static func items(_ sessions: [TmuxSession], monitor: TmuxMonitor, now: Date = Date(),
                      open: @escaping (String) -> Void) -> [NSMenuItem] {
        sessions.map { session in
            let item = NSMenuItem(title: title(session, now: now), action: nil, keyEquivalent: "")
            let sub = NSMenu()
            // tmux counts an ignore-size client's size when no other client is attached: say so.
            for (name, argv) in [("Watch (resizes if no one else is attached)", monitor.watchArguments(session)),
                                 ("Attach", monitor.attachArguments(session))] {
                guard let argv else { continue }
                sub.addItem(TmuxMenuItem(name) { open(TmuxMonitor.commandLine(argv)) })
            }
            item.submenu = sub
            return item
        }
    }

    static func title(_ s: TmuxSession, now: Date) -> String {
        var parts = [s.name, s.shown?.command ?? "", s.shown?.title ?? "", ago(s.activity, now: now)]
        if s.owner.probably { parts.append("(probably this pane's)") }
        return parts.filter { !$0.isEmpty }.joined(separator: " - ")
    }

    static func ago(_ date: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600) h ago" }
        return "\(s / 86400) d ago"
    }

    static func menu(workspace: String, monitor: TmuxMonitor, open: @escaping (String) -> Void) -> NSMenu {
        let menu = NSMenu()
        for item in items(monitor.sessions(in: workspace), monitor: monitor, open: open) { menu.addItem(item) }
        return menu
    }

    /// "Other tmux Sessions": those no open workspace owns; nil when there are none.
    static func unownedItem(monitor: TmuxMonitor, workspaces: Set<String>,
                            open: @escaping (String) -> Void) -> NSMenuItem? {
        let list = monitor.unowned(open: workspaces)
        guard !list.isEmpty else { return nil }
        let item = NSMenuItem(title: "Other tmux Sessions", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for i in items(list, monitor: monitor, open: open) { sub.addItem(i) }
        item.submenu = sub
        return item
    }
}

/// A menu item that runs a closure.
final class TmuxMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run() }
}

struct TmuxRow: View {
    let monitor: TmuxMonitor
    let workspaceID: String
    let open: (String) -> Void

    var body: some View {
        if let line = monitor.line(workspace: workspaceID) {
            Button {
                let menu = TmuxMenu.menu(workspace: workspaceID, monitor: monitor, open: open)
                monitor.acknowledge(workspace: workspaceID)
                if !menu.items.isEmpty { menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }
            } label: {
                Text(verbatim: line).font(.caption).foregroundStyle(BrattyTokens.Colors.textSecondary.color).lineLimit(1)
            }
            .buttonStyle(.plain)
        }
    }
}
