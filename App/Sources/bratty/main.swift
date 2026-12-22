#if !arch(arm64)
#error("Bratty supports Apple silicon only")
#endif

// bratty: one window, a sidebar of workspaces, each a split tree of Ghostty surfaces.
//
// BRATTY_HEADLESS=1: never show anything or take focus —
// prohibited activation policy (no Dock / app switcher), borderless window far
// off-screen, no activation, no system notifications, no onboarding sheet.
// Used for measurements and automation.
//
// BRATTY_WINDOW_SIZE=<w>x<h> (headless only): the offscreen window's size in points (default
// 1280x800), for memory budgets at other sizes.
//
// BRATTY_SNAPSHOT=<path.png>: render the window to a PNG ~2s after launch, then quit
// (BRATTY_SNAPSHOT_DELAY overrides the delay in seconds).

import AppKit
import GhosttyKit
import BrattyHooks
import BrattyTerminal
import BrattyUI

let env = ProcessInfo.processInfo.environment
let headless = env["BRATTY_HEADLESS"] == "1"
// Headless runs are automation (tests, benchmarks, README renders): they must never read or
// write the user's real state dir (layout.json, sockets, History index).
if headless, (env["BRATTY_STATE_DIR"] ?? "").isEmpty {
    FileHandle.standardError.write("bratty: BRATTY_HEADLESS=1 needs an explicit BRATTY_STATE_DIR (never the real one)\n".data(using: .utf8)!)
    exit(2)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var runtime: GhosttyRuntime!
    var controller: BrattyController!
    private var pendingDirectories: [String] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Debug aid: force the app appearance without touching the system setting.
        switch env["BRATTY_APPEARANCE"] {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }

        guard let runtime = GhosttyRuntime() else {
            NSLog("bratty: failed to initialize libghostty")
            exit(1)
        }
        self.runtime = runtime
        let controller = BrattyController(runtime: runtime, headless: headless)
        // AppKit can deliver folder opens before applicationDidFinishLaunching.
        let openingDirectories = pendingDirectories
        pendingDirectories = []
        controller.buildMainMenu()
        let size = (headless ? env["BRATTY_WINDOW_SIZE"] : nil)?.split(separator: "x").compactMap { Double($0) }
        if let size, size.count == 2 {
            controller.start(windowFrame: NSRect(x: 0, y: 0, width: size[0], height: size[1]),
                             openingDirectories: openingDirectories)
        } else {
            controller.start(openingDirectories: openingDirectories)
        }
        if controller.unsafeStateDir {
            let msg = "Bratty's state folder isn't private to you: \(controller.paths.stateDir.path)"
            FileHandle.standardError.write(Data("bratty: \(msg)\n".utf8))
            if !headless {
                let alert = NSAlert()
                alert.messageText = "Bratty can't start"
                alert.informativeText = msg
                alert.runModal()
            }
            exit(1)
        }
        if controller.alreadyRunning {
            _ = ControlServer.handOff(path: controller.paths.controlSocket)
            exit(0)
        }
        self.controller = controller
        openPendingDirectories()
        if !headless {
            NSApp.activate(ignoringOtherApps: true)
            // Coming from cmux: offer to bring the setup over first, then the hooks.
            controller.offerCmuxImportIfNeeded { controller.offerHooksOnboardingIfNeeded() }
        }

        if let out = env["BRATTY_SNAPSHOT"] {
            let delay = Double(env["BRATTY_SNAPSHOT_DELAY"] ?? "") ?? 2
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                do { try controller.snapshotPNG(to: URL(fileURLWithPath: out)) } catch { NSLog("bratty: snapshot: %@", "\(error)") }
                NSApp.terminate(nil)
            }
        }
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL {
            let path = url.path
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                pendingDirectories.append(path)
            }
        }
        openPendingDirectories()
    }

    @MainActor
    private func openPendingDirectories() {
        guard let controller, !pendingDirectories.isEmpty else { return }
        let directories = pendingDirectories
        pendingDirectories = []
        for cwd in directories { controller.newWorkspace(cwd: cwd) }
        if !headless { controller.reopenWindow() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutdown()
    }

    // Closing the window keeps Bratty and its panes running (Dock icon / ⌘N reopen it).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller?.reopenWindow()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        controller?.shouldTerminate() ?? .terminateNow
    }
}

// `bratty --bratty-index ...`: History's background indexer (a child of the app), no UI.
if let code = HistoryIndexer.runIfRequested() { exit(code) }

// One Bratty per state dir: an exclusive lock on <stateDir>/bratty.lock, taken before anything else
// (two launches at once both find no socket yet). A second launch asks the running one to come
// forward and exits: it never restores the layout, starts panes or takes over the sockets.
// The lock is held for the life of the process (closed by the kernel when it exits, never
// inherited by panes: close-on-exec).
let launchPaths = BrattyPaths()
try? FileManager.default.createDirectory(at: launchPaths.stateDir, withIntermediateDirectories: true,
                                         attributes: [.posixPermissions: 0o700])
let instanceLock = open(launchPaths.stateDir.appendingPathComponent("bratty.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
if instanceLock < 0 {
    // No lock file (unwritable state dir): at least never start next to a live instance.
    if ControlServer.handOff(path: launchPaths.controlSocket) { exit(0) }
} else if flock(instanceLock, LOCK_EX | LOCK_NB) != 0 {
    // The running one may still be starting: give its control socket a few seconds to answer.
    for _ in 0..<50 {
        if ControlServer.handOff(path: launchPaths.controlSocket) { break }
        usleep(100_000)
    }
    exit(0)
}

// A clean environment for the panes (and for libghostty's own resources lookup), like
// Ghostty.app launched from the Dock: nothing from the terminal / Claude session Bratty was
// started from. GHOSTTY_RESOURCES_DIR is kept only when it points into this bundle (or for
// headless automation, which sets it on purpose).
if !headless, let res = env["GHOSTTY_RESOURCES_DIR"], !res.hasPrefix(Bundle.main.bundlePath) {
    unsetenv("GHOSTTY_RESOURCES_DIR")
}
BrattyController.sanitizeInheritedEnvironment()

// Initialize Ghostty global state before anything else (as Ghostty.app does).
if ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) != GHOSTTY_SUCCESS {
    FileHandle.standardError.write("bratty: ghostty_init failed\n".data(using: .utf8)!)
    exit(1)
}

// Moving from lmux: once, while Bratty has no state of its own (under the lock, before anything reads it,
// and before the signal handlers: a kill during the copy just ends the process, and it is tried again).
if !headless, instanceLock >= 0 { importFromLmux() }

@MainActor func importFromLmux() {
    func show(_ title: String, _ text: String, buttons: [String]) -> NSApplication.ModalResponse {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        for button in buttons { alert.addButton(withTitle: button) }
        if buttons.last == "Quit" { alert.buttons.last?.keyEquivalent = "\u{1b}" }
        return alert.runModal()
    }
    let outcome = LmuxImport.run(stateDir: launchPaths.stateDir, environment: env) { problem in
        let buttons = ["Try Again", "Start Without Copying", "Quit"]
        let answer: NSApplication.ModalResponse
        switch problem {
        case .lmuxRunning:
            answer = show("Quit lmux first", "Bratty copies your lmux settings, layout and history at its first "
                + "start, and can only do that while lmux is not running. Quit lmux, then choose Try Again.", buttons: buttons)
        case .failed(let why):
            answer = show("Couldn't copy from lmux", "\(why)\n\nNothing of lmux's was changed. Choose Quit to try "
                + "again at the next start.", buttons: buttons)
        }
        switch answer {
        case .alertFirstButtonReturn: return .tryAgain
        case .alertSecondButtonReturn: return .startWithoutCopying
        default: return .quit
        }
    }
    switch outcome {
    case .quit: exit(0)
    case .copied(let notCopied) where !notCopied.isEmpty:
        let more = notCopied.count > 20 ? "\nand \(notCopied.count - 20) more" : ""
        _ = show("Some of lmux's files were not copied",
                 "They are still in lmux's folder:\n\n" + notCopied.prefix(20).joined(separator: "\n") + more, buttons: ["OK"])
    default: break
    }
}

// SIGTERM (kill, logout), SIGINT, SIGHUP: the same shutdown as ⌘Q (without its confirmation),
// so the panes' processes are hung up instead of orphaned.
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler {
        MainActor.assumeIsolated { (NSApp.delegate as? AppDelegate)?.controller?.shutdown() }
        exit(0)
    }
    src.resume()
    signalSources.append(src)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(headless ? .prohibited : .regular)
app.run()
