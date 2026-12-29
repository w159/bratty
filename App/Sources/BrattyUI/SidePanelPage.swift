import AppKit
import BrattyInspect

// Contract: pages of the right-hand sidebar (implementer-8f04 owns SidePanel*.swift; the app copy
// of this file is App/Sources/BrattyUI/SidePanelPage.swift, do not add a second one).
// Member 7: implement SidePanelPage for .steps, .session, .terminals and register each with
//   SidePanelPages.make[.steps] = { controller in MyStepsPage(controller: controller) }
// before the panel is first shown (e.g. from a static `register()` you call in your own file).
// SwiftUI pages: return an NSHostingView as `view`. Colors: BrattyTokens only.

enum SidePanelKind: String, Codable, CaseIterable {
    case files, changes, steps, session, terminals, board
}

/// What the focused pane is; the panel calls `follow` when any of it changes.
struct SidePanelContext: Equatable {
    var workspaceID: String
    var paneID: String?
    var directory: String?
    /// Set when the pane runs ssh.
    var ssh: SSHDestination?
    var agentSessionID: String?
    var agent: InspectAgent
    var transcriptPath: String?
}

@MainActor protocol SidePanelPage: AnyObject {
    /// Fills the area under the tab strip; the panel sets its frame.
    var view: NSView { get }
    func follow(_ context: SidePanelContext)
    /// False: the tab or the panel is hidden, stop timers and watchers.
    func setShown(_ shown: Bool)
}

@MainActor enum SidePanelPages {
    static var make: [SidePanelKind: (BrattyController) -> any SidePanelPage] = [:]
}
