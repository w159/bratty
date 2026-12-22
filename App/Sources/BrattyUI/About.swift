import AppKit
import BrattyTokens
import SwiftUI

// The About window: mark, wordmark, version, the line, and where to read more.

struct AboutView: View {
    static let line = "The terminal for agents that want attention."

    /// The bundled file, or its page in the repository when run outside a bundle.
    private static func document(_ name: String, _ path: String) -> URL {
        Bundle.main.url(forResource: name, withExtension: nil)
            ?? URL(string: "https://github.com/w159/bratty/blob/main/\(path)")!
    }

    static var links: [(title: String, url: URL)] {
        [("Repository", URL(string: "https://github.com/w159/bratty")!),
         ("License", document("LICENSE", "LICENSE")),
         ("Third-party notices", document("THIRD_PARTY_NOTICES.md", "App/THIRD_PARTY_NOTICES.md")),
         ("Credits", URL(string: "https://github.com/w159/bratty#credits")!)]
    }

    private var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).map { "Version \($0)" }
            ?? "Development build"
    }

    var body: some View {
        VStack(spacing: 8) {
            BrattyMark(animated: true).frame(width: 96)
            Text("bratty").font(.system(size: 28, weight: .bold, design: .rounded))
            Text(version).font(.system(size: 11)).foregroundStyle(BrattyTokens.Colors.textSecondary.color).textSelection(.enabled)
            Text(Self.line).font(.system(size: 13)).multilineTextAlignment(.center)
            HStack(spacing: 12) {
                ForEach(Self.links, id: \.title) { link in
                    Button(link.title) { NSWorkspace.shared.open(link.url) }.buttonStyle(.plain).foregroundStyle(BrattyTokens.Colors.link.color)
                }
            }
            .font(.system(size: 11))
            .tint(BrattyTokens.Colors.accent.color)
            .padding(.top, 8)
        }
        .padding(24)
        .frame(width: 420)
    }
}

extension BrattyController {
    /// The app menu's About Bratty. A new view each time it opens, so the mark winks once.
    @objc public func showAbout() {
        let w: NSWindow
        if let existing = aboutWindow {
            w = existing
        } else {
            w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
            w.title = "About Bratty"
            w.isReleasedWhenClosed = false
            aboutWindow = w
        }
        if !w.isVisible {
            let host = NSHostingController(rootView: AboutView())
            w.contentViewController = host
            w.setContentSize(host.view.fittingSize)
            w.center()
        }
        guard !headless else { return }
        w.makeKeyAndOrderFront(nil)
    }
}
