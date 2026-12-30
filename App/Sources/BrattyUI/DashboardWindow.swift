import AppKit
import SwiftUI
import BrattyTokens

private typealias T = BrattyTokens

extension BrattyController {
    static let dashboardSize = NSSize(width: 1320, height: 860)
    static let dashboardMinimum = NSSize(width: 1000, height: 640)

    @objc public func openDashboard() { showDashboard(nil) }

    func openDashboard(_ page: DashboardPage) { showDashboard(page) }

    private func showDashboard(_ page: DashboardPage?) {
        let w = dashboardWindow ?? makeDashboardWindow()
        dashboardWindow = w
        dashboardModel?.closed = false
        if let page { dashboardModel?.page = page }
        history.start()
        AgentTools.refresh()
        guard !headless else { return }
        if !w.isVisible, w.frameAutosaveName.isEmpty { w.center(); w.setFrameAutosaveName("bratty.dashboard") }
        w.makeKeyAndOrderFront(nil)
    }

    private func makeDashboardWindow() -> NSWindow {
        let m = DashboardModel(controller: self)
        dashboardModel = m
        let host = NSHostingController(rootView: DashboardRootView(model: m))
        host.sizingOptions = []
        let w = BrattyWindow(contentViewController: host)
        w.controller = self
        watchDashboard(w)
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        // One surface, as the main window: the traffic lights sit over the navigation.
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.title = "Dashboard"
        w.backgroundColor = T.Colors.windowBackground.nsColor
        w.isReleasedWhenClosed = false
        w.setContentSize(Self.dashboardSize)
        w.contentMinSize = Self.dashboardMinimum
        return w
    }
}

struct DashboardRootView: View {
    @Bindable var model: DashboardModel
    @State private var agentSetup = AgentSetupModel()

    var body: some View {
        HStack(spacing: 0) {
            // A closed window is kept, and SwiftUI would go on updating it for every agent event.
            if model.closed {
                Color.clear.frame(width: 200)   // the width of the navigation: a kept terminal must not resize
            } else {
                navigation
            }
            Hairline(vertical: true)
            VStack(spacing: 0) {
                if let e = model.stateError {
                    Label(e, systemImage: "exclamationmark.triangle").dashText(T.Typography.body, T.Colors.stateFailed)
                        .padding(T.Spacing.m).padding(.top, T.Spacing.xxl).frame(maxWidth: .infinity, alignment: .leading)
                }
                page.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background(T.Colors.windowBackground.color)
        }
        .tint(T.Colors.accent.color)
        // Under the hairlines too: they are translucent.
        .background(T.Colors.windowBackground.color)
        .ignoresSafeArea()
        .confirmationDialog("Push to the remote?", isPresented: Binding(get: { model.pushConfirm != nil },
                                                                        set: { if !$0 { model.pushConfirm = nil } })) {
            Button(pushTitle) {
                let paths = model.pushConfirm ?? []
                Task { await model.run(.push, on: paths) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(pushMessage)
        }
        .task {
            await model.scan()
            await model.loadUsage()
            // Refreshes only while the window can be seen.
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard model.controller?.dashboardWindow?.occlusionState.contains(.visible) == true else { continue }
                tick += 1
                if model.state.autoFetch, tick % 15 == 0 { model.autoFetchRound() }
                await model.refreshActivity()
                await model.scan()
            }
        }
        .task {
            while !Task.isCancelled {
                await model.refreshAgents()
                repeat { try? await Task.sleep(for: .seconds(4)) }
                    while !Task.isCancelled && model.controller?.dashboardWindow?.occlusionState.contains(.visible) != true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { n in
            guard n.object as? NSWindow === model.controller?.dashboardWindow else { return }
            Task { await model.refreshActivity(); await model.scan() }
        }
    }

    private var pushTitle: String {
        let n = model.pushConfirm?.count ?? 0
        return n == 1 ? "Push 1 repo" : "Push \(n) repos"
    }

    private var pushMessage: String {
        (model.pushConfirm ?? []).compactMap { model.repos[$0] }
            .map { "\(plainText($0.name)): \($0.upstream == nil ? "new branch" : "\($0.ahead) commits")" }
            .joined(separator: "\n")
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: T.Spacing.xxs) {
            ForEach(Array(DashboardPage.listed.enumerated()), id: \.element) { i, page in
                NavigationRow(page: page, selected: model.page == page, count: count(page)) {
                    withAnimation(DashMotion.quick) { model.page = page }
                }
                .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            openWorkspaces
            Spacer(minLength: 0)
            HStack(spacing: T.Spacing.s) {
                if model.scanning {
                    ProgressView().controlSize(.mini).accessibilityHidden(true)
                    Text("Scanning...")
                } else if let at = model.lastScan {
                    Text("Updated \(at.formatted(date: .omitted, time: .shortened))")
                        .help(at.formatted(date: .abbreviated, time: .standard))
                }
            }
            .dashText(T.Typography.rowMeta, T.Colors.textTertiary).monospacedDigit()
            .padding(.horizontal, T.Spacing.m).frame(height: 18)
        }
        // Below the traffic lights.
        .padding(.horizontal, T.Spacing.m + 2).padding(.top, 48).padding(.bottom, T.Spacing.l)
        .frame(width: 200)
        .background(T.Colors.sidebarBackground.color)
    }

    /// The workspaces of the main window, worked in here.
    @ViewBuilder private var openWorkspaces: some View {
        if let c = model.controller {
            HStack {
                SectionTitle(text: "Open")
                Spacer()
                Button { model.show(c.newWorkspace()) } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(T.Colors.textTertiary.color).frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("New terminal").accessibilityLabel("New terminal")
            }
            .padding(.leading, T.Spacing.m).padding(.top, T.Spacing.xl)
            ScrollView {
                VStack(spacing: T.Spacing.xxs) {
                    ForEach(c.model.workspaces) { ws in
                        OpenWorkspaceRow(workspace: ws, selected: model.page == .terminals && c.model.selectedID == ws.id,
                                         pick: { c.select(ws); model.show(ws) }, close: { c.requestCloseWorkspaces([ws]) })
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    /// Only what asks for something: agents waiting, repos to look at, open tasks.
    private func count(_ page: DashboardPage) -> (n: Int, loud: Bool)? {
        let n = switch page {
        case .overview: model.live.count { $0.needsYou || $0.failed }
        case .projects: model.attention.count
        case .tasks: model.activeTaskCount
        case .activity, .agents, .terminals: 0
        }
        return n > 0 ? (n, page == .overview) : nil
    }

    /// Closed, only the pages over all repos and sessions go. The others are cheap, and hold unsaved
    /// text (Agents) or the live terminals.
    @ViewBuilder private var page: some View {
        switch model.page {
        case .overview where model.closed, .activity where model.closed: Color.clear
        case .overview: DashboardOverview(model: model)
        case .projects: DashboardProjects(model: model)
        case .activity: DashboardActivity(model: model)
        case .tasks: DashboardTasks(model: model)
        case .agents: AgentSetupView(model: agentSetup)
        case .terminals: DashboardTerminals(model: model)
        }
    }
}

private struct NavigationRow: View {
    let page: DashboardPage
    let selected: Bool
    let count: (n: Int, loud: Bool)?
    let pick: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            HStack(spacing: T.Spacing.m) {
                Image(systemName: page.symbol).font(.system(size: 13, weight: .medium))
                    .foregroundStyle((selected ? T.Colors.accent : T.Colors.textTertiary).color)
                    .frame(width: 20).accessibilityHidden(true)
                Text(page.title).dashText(T.Typography.rowTitle, selected ? T.Colors.textPrimary : T.Colors.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let count {
                    Text("\(count.n)").font(T.Typography.rowMeta.font.weight(.semibold)).monospacedDigit()
                        .foregroundStyle((count.loud ? T.Colors.onAccent : T.Colors.textTertiary).color)
                        .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 16)
                        .background(count.loud ? T.Colors.accent.color : .clear, in: Capsule())
                }
            }
            .padding(.horizontal, T.Spacing.m).frame(height: 30)
            .background(selected ? T.Colors.rowSelected.color : hovering ? T.Colors.rowHover.color : .clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
