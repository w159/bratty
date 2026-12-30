import AppKit
import BrattyTokens
import SwiftUI

private typealias T = BrattyTokens

// The selected workspace's terminals are one view tree. It sits in the window in use: the main
// window, or the Dashboard while its Terminals page is open. Nothing restarts when it moves.

/// The Dashboard's place for that view tree, with the right sidebar beside it as in the main window.
final class DashboardStage: FlippedView {
    weak var controller: BrattyController?
    private let away = StageNote("This workspace is open in the main window. Click to bring it here.")

    init(controller: BrattyController?) {
        self.controller = controller
        super.init(frame: .zero)
        addSubview(away)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let controller else { return }
        if window != nil {
            controller.dashboardStage = self
            // A Dashboard behind the main window takes it when it becomes the key window.
            if controller.headless || window?.isKeyWindow == true { controller.moveStage(to: self) }
        } else if controller.stageRoot === self {
            controller.moveStage(to: controller.root)
        }
    }

    override func layout() {
        super.layout()
        controller?.layoutStage(in: self, area: bounds)
        away.isHidden = controller?.stageRoot === self
        away.frame = bounds
    }
}

/// One quiet line in the middle of an empty terminal area.
final class StageNote: FlippedView {
    private let label: NSTextField

    init(_ text: String) {
        label = NSTextField(wrappingLabelWithString: text)
        label.isSelectable = false
        label.alignment = .center
        label.font = T.Typography.body.nsFont
        super.init(frame: .zero)
        isHidden = true
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        label.textColor = T.Colors.textSecondary.nsColor
        let width = min(360, max(0, bounds.width - 48))
        label.frame = NSRect(x: (bounds.width - width) / 2, y: bounds.height / 2 - 20, width: width, height: 40)
    }
}

struct DashboardStageView: NSViewRepresentable {
    weak var controller: BrattyController?
    func makeNSView(context: Context) -> DashboardStage { DashboardStage(controller: controller) }
    func updateNSView(_ view: DashboardStage, context: Context) {}
}

extension BrattyController {
    /// The view that holds the terminals now: the main window's root or the Dashboard's page.
    var stageRoot: NSView { root.content.superview ?? root }
    /// The window the terminals are in.
    var stageWindow: NSWindow { root?.content.window ?? window }

    func moveStage(to host: NSView) {
        guard root != nil, host !== stageRoot else { return }
        // A surface taken out of a window while first responder never hears that it lost the keyboard.
        stageWindow.makeFirstResponder(nil)
        if host === root { host.addSubview(root.content, positioned: .above, relativeTo: root.away) } else { host.addSubview(root.content) }
        if let sidePanel { host.addSubview(sidePanel) }
        root.needsLayout = true
        dashboardStage?.needsLayout = true
        host.layoutSubtreeIfNeeded()
        syncOcclusion()
        focusCurrent()
    }

    func layoutStage() {
        root.needsLayout = true
        dashboardStage?.needsLayout = true
    }

    /// The right sidebar takes the trailing side; the terminal keeps at least 240pt.
    func layoutStage(in host: NSView, area: NSRect) {
        guard host === stageRoot else { return }
        var side: CGFloat = 0
        if let panel = sidePanel, !panel.isHidden {
            side = max(0, min(panel.width, area.width - 240))
            panel.frame = NSRect(x: area.maxX - side, y: area.minY, width: side, height: area.height)
        }
        root.content.frame = NSRect(x: area.minX, y: area.minY, width: max(0, area.width - side), height: area.height)
    }

    /// Follows the Dashboard window as the main window's delegate follows that one.
    func watchDashboard(_ dashboard: NSWindow) {
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: dashboard, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let stage = self.dashboardStage { self.moveStage(to: stage) }
                self.syncSurfaceFocus()
                self.refreshPaneChrome()
            }
        }
        center.addObserver(forName: NSWindow.didResignKeyNotification, object: dashboard, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSurfaceFocus() }
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: dashboard, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dashboardModel?.closed = true }
        }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            center.addObserver(forName: name, object: dashboard, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncOcclusion() }
            }
        }
    }
}

/// The Dashboard's Terminals page: the selected workspace, worked in right here.
struct DashboardTerminals: View {
    let model: DashboardModel

    var body: some View {
        VStack(spacing: 0) {
            if let controller = model.controller, let ws = controller.model.selected {
                HStack(spacing: T.Spacing.m) {
                    Text(plainText(ws.title)).dashText(T.Typography.rowTitle).lineLimit(1).layoutPriority(1)
                    Text(plainText(ws.rowHelp)).dashText(T.Typography.rowMeta, T.Colors.textTertiary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: T.Spacing.m)
                    button("plus", "New tab") { if let pane = ws.focusedPane { controller.newTab(pane) } }
                    button("rectangle.split.2x1", "Split right") { if let pane = ws.focusedPane { controller.split(pane, .right) } }
                    button("rectangle.split.1x2", "Split down") { if let pane = ws.focusedPane { controller.split(pane, .down) } }
                    button("sidebar.trailing", "Right sidebar") { controller.toggleSidePanel() }
                    button("macwindow", "Show in the main window") { controller.reopenWindow(); controller.window.makeKeyAndOrderFront(nil) }
                }
                .padding(.horizontal, T.Spacing.l).frame(height: 38)
                Hairline()
            }
            DashboardStageView(controller: model.controller)
        }
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(T.Colors.textSecondary.color)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

/// An open workspace in the Dashboard's navigation.
struct OpenWorkspaceRow: View {
    let workspace: Workspace
    let selected: Bool
    let pick: () -> Void
    let close: () -> Void
    @State private var hovering = false

    private var state: (color: BrattyTokens.DynamicColor, label: String)? {
        switch workspace.rowState {
        case .idle: nil
        case .running: (T.Colors.accent, "Working")
        case .needsInput: (T.Colors.stateNeedsInput, "Needs you")
        case .done: (T.Colors.stateDone, "Done")
        case .failed: (T.Colors.stateFailed, "Failed")
        }
    }

    var body: some View {
        Button(action: pick) {
            HStack(spacing: T.Spacing.m) {
                Group {
                    if let agent = workspace.primary?.agentName {
                        AgentMark(agent: agent, size: 16)
                    } else {
                        Image(systemName: "terminal").font(.system(size: 11)).foregroundStyle(T.Colors.textTertiary.color)
                    }
                }
                .frame(width: 20).accessibilityHidden(true)
                Text(plainText(workspace.title)).lineLimit(1)
                    .dashText(T.Typography.rowSubtitle, selected ? T.Colors.textPrimary : T.Colors.textSecondary)
                Spacer(minLength: 0)
                if let state {
                    Circle().fill(state.color.color).frame(width: 7, height: 7).accessibilityLabel(state.label).help(state.label)
                }
            }
            .padding(.horizontal, T.Spacing.m).frame(height: 28)
            .background(selected ? T.Colors.rowSelected.color : hovering ? T.Colors.rowHover.color : .clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(workspace.rowHelp)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu { Button("Close Workspace", action: close) }
    }
}
