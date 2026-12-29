// Bratty app harness: drives the real BrattyController headlessly (no window on
// screen, no focus change, no system notifications) through synthesized
// keys/clicks, the real hook socket and the real CLI.
//
//   bratty-apptest                 workspaces, splits, focus, hooks, CLI, installer; saves layout
//   bratty-apptest --restore       relaunch on the saved layout and check the round trip
//   bratty-apptest --newuser       a new user's first days: README shortcuts, user keybinds, edge cases, cmux leftovers
//   bratty-apptest --compat        real programs outside the happy path (see Compat.swift)
//   bratty-apptest --parity        Ghostty parity: scrollback scroller, link hover / ⌘-click
//   bratty-apptest --titlebar      titlebar buttons + ⇧⌘H in the real titled chrome (never shown)
//   bratty-apptest --attention     unattended rows breathe after the reminder delay (fake clock), idle CPU
//   bratty-apptest --status-extras subagent count, bypass / auto badge, usage-limit wait, quiet hint (fake clock);
//                                --status-extras-shots D: their dark / light PNGs
//   bratty-apptest --settings      Settings window, theme / font writes + live reload, cmux import (fixtures)
//   bratty-apptest --icon-build    write assets/icons/* and assets/AppIcon.icns (assets/make-icns.sh)
//   bratty-apptest --icon-shots [D]  the app icons and the Settings section as PNGs (.atlas/evidence/icon-shots)
//   bratty-apptest --cmux-real D  dry-run the cmux import on a COPY of real cmux files (BRATTY_CMUX_HOME), PNGs into D
//   bratty-apptest --bell          the bell's notification list (rows, read state, keys, cap)
//   bratty-apptest --sidebar       row × on hover, ⌘/⇧-click multi-selection, closing (idle shells, busy panes)
//   bratty-apptest --row-shots D   every sidebar row state, dark / light PNGs into D
//   bratty-apptest --zoom-clear-reorder  split zoom, Clear Status, sidebar drag-to-reorder
//   bratty-apptest --pane-tabs     tabs in a pane (keys, strip, status, splits, CLI, layout); --pane-tabs-restore: the relaunch
//   bratty-apptest --new-workspace-dir   where ⌘N / splits start (Ghostty's working-directory keys);
//                                      --new-workspace-dir-restore: a relaunch keeps saved directories
//   bratty-apptest --big           a fresh process: 50MB transcript, memory budget, incremental parsing
//   bratty-apptest --contrast      text stays readable across theme pairs (pixels; --contrast-matrix D: QA report)
//   bratty-apptest --screenshots D render dark/light window PNGs into D
//   bratty-apptest --readme D      README hero PNGs + GIFs (App/scripts/readme.sh), --readme-light D: light.gif
//   bratty-apptest --hero D [--light]  the hero video's frames, poster and still (readme.sh hero)
//   bratty-apptest --codex         Codex CLI: a fake codex sends real payloads through bratty-hook (temp CODEX_HOME);
//                                --codex-restore checks the saved Codex pane comes back with codex resume
//   bratty-apptest --agents        any program's own status (OSC 7501 app=), bratty wait, bratty list --json
//   bratty-apptest --agent-manager the agent inventory (fixtures); --agent-sync: syncing it
//   bratty-apptest --browser-ssh   links from ssh panes, through the host (a fake ssh)
//   bratty-apptest --tmux          tmux sessions per workspace, on a private test server
//   bratty-apptest --web-extensions   web extensions in browser tabs
//   bratty-apptest --gpu-idle      idle surfaces release / rebuild GPU resources (scripts/ghostty.patch) under stress
//   bratty-apptest --images        a Kitty graphics image draws in a pane, answers the query, survives the idle release
//   bratty-apptest --codex-real    the real Codex CLI against a mock model (App/scripts/codexreal.sh), then --codex-real-restore
//   bratty-apptest --scrollback    plain shell panes save their output at quit; --scrollback-restore shows it again
//   bratty-apptest --security      pane tokens, external send, typed commands, transcript paths, links, socket caps
//   bratty-apptest --rewind        ✎ × ⌘Z on a faithful fake of Claude Code's rewind menu (also in the main pass)
//   bratty-apptest --e2e-bench     real Claude Code: rewind timings, back-outs, menu frames (RewindBench.swift)
//   bratty-apptest --e2e           real Claude Code (offline, mock API) edit / remove / undo / copy, see E2E.swift
//   bratty-apptest --e2e-hover     real Claude Code: the hover band, pill and × on each turn, see E2EHover.swift
//   bratty-apptest --e2e-running   real Claude Code: ✎ / × on the turn Claude is still on, see E2ERunning.swift
//   Also: --regressions, --real-window (CI only), --updater, --browser, --browser-shots D, --ssh-editor, --editor-shots D,
//         --ssh-follow, --ssh-files, --ssh-files-ui, --remote-files-shots D, --files-page, --files-page-shots D, --esc-idle, --latency, --contrast-cost,
//         --settings-shots D, --bell-shots D, --feedback-shots D, --polish-shots D. An unknown --flag exits 2 with this list.
//
// Needs (set by App/scripts/apptest.sh): BRATTY_HEADLESS=1, BRATTY_STATE_DIR,
// BRATTY_PANE_COMMAND (sink script), BRATTY_SINK_DIR, BRATTY_BIN_DIR.

import AppKit
import GhosttyKit
import BrattyHooks
import BrattyTerminal
@testable import BrattyUI

// The History indexer helper (the harness points HistoryModel.helper at itself).
if let code = HistoryIndexer.runIfRequested() { exit(code) }

// Never the user's real state dir (layout.json, sockets).
if (ProcessInfo.processInfo.environment["BRATTY_STATE_DIR"] ?? "").isEmpty {
    print("bratty-apptest: set BRATTY_STATE_DIR to a temp dir (App/scripts/apptest.sh does)")
    exit(2)
}

// Nor the user's config or agent folders (a direct --settings run once overwrote ~/.config/bratty/config).
if let problem = unsafeHarnessPath() {
    print("bratty-apptest: \(problem) (App/scripts/apptest.sh sets it)")
    exit(2)
}
// Same clean pane environment as the app (before ghostty_init, see sanitizeInheritedEnvironment).
BrattyController.sanitizeInheritedEnvironment()
// --security: variables Hide secrets is checked against (made-up values; ghostty_init below sees them).
if CommandLine.arguments.contains("--security") {
    setenv("FAKE_TEST_TOKEN", "made-up-1", 1)
    setenv("FAKE_TEST_KEEP_TOKEN", "made-up-2", 1)
}

if ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) != GHOSTTY_SUCCESS {
    print("ghostty_init failed")
    exit(2)
}
setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
// Never in the Dock or ⌘Tab, never activated (--real-window, CI only, switches to .regular).
app.setActivationPolicy(.prohibited)

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            let args = CommandLine.arguments
            let code: Int32
            if args.contains("--real-window") {
                code = await runRealWindow()
            } else if args.contains("--regressions") {
                code = await runRegressions()
            } else if args.contains("--scrollback-restore") {
                code = await runScrollbackRestore()
            } else if args.contains("--scrollback") {
                code = await runScrollback()
            } else if args.contains("--gpu-idle") {
                code = await runGpuIdle()
            } else if args.contains("--images") {
                code = await runImages()
            } else if args.contains("--codex-real-restore") {
                code = await runCodexRealRestore()
            } else if args.contains("--codex-real") {
                code = await runCodexReal()
            } else if args.contains("--codex-restore") {
                code = await runCodexRestore()
            } else if args.contains("--agents") {
                code = await runAgents()
            } else if args.contains("--agent-manager") {
                code = await runAgentManager()
            } else if args.contains("--agent-sync") {
                code = await runAgentSync()
            } else if args.contains("--tmux") {
                code = await runTmux()
            } else if args.contains("--web-extensions") {
                code = await runWebExtensions()
            } else if args.contains("--browser-ssh") {
                code = await runSSHBrowser()
            } else if args.contains("--codex") {
                code = await runCodex()
            } else if args.contains("--e2e-bench") {
                code = await runRewindBench()
            } else if args.contains("--e2e-hover") {
                code = await runE2EHover()
            } else if args.contains("--e2e-running") {
                code = await runE2ERunning()
            } else if args.contains("--e2e") {
                code = await runE2E()
            } else if args.contains("--rewind") {
                code = await runRewind()
            } else if args.contains("--newuser") {
                code = await runNewUser()
            } else if args.contains("--security") {
                code = await runSecurity()
            } else if args.contains("--contrast-cost") {
                code = await runContrastCost()
            } else if let i = args.firstIndex(of: "--remote-files-shots") {
                let dir = i + 1 < args.count ? args[i + 1] : "/tmp/bratty-scratch/files-shots"
                code = await runFilesPageShots(URL(fileURLWithPath: dir))
            } else if args.contains("--files-page") {
                code = await runFilesPage()
            } else if let i = args.firstIndex(of: "--files-page-shots"), i + 1 < args.count {
                code = await runFilesPageShots(URL(fileURLWithPath: args[i + 1]))
            } else if let i = args.firstIndex(of: "--side-panel-shots"), i + 1 < args.count {
                code = await runSidePanel(shots: URL(fileURLWithPath: args[i + 1]))
            } else if args.contains("--side-panel") {
                code = await runSidePanel()
            } else if args.contains("--contrast") {
                code = await runContrast()
            } else if let i = args.firstIndex(of: "--contrast-matrix"), i + 1 < args.count {
                code = await runContrastMatrix(URL(fileURLWithPath: args[i + 1]))
            } else if args.contains("--compat") {
                code = await runCompat()
            } else if args.contains("--parity") {
                code = await runParity()
            } else if args.contains("--updater") {
                code = await runUpdater()
            } else if args.contains("--browser") {
                code = await runBrowser()
            } else if let i = args.firstIndex(of: "--browser-shots"), i + 1 < args.count {
                code = await runBrowserShots(URL(fileURLWithPath: args[i + 1]))
            } else if args.contains("--ssh-editor") {
                code = await runSSHEditor()
            } else if let i = args.firstIndex(of: "--content-shots"), i + 1 < args.count {
                code = await runContentShots(URL(fileURLWithPath: args[i + 1]))
            } else if let i = args.firstIndex(of: "--editor-shots"), i + 1 < args.count {
                code = await runEditorShots(URL(fileURLWithPath: args[i + 1]))
            } else if args.contains("--ssh-follow") {
                code = await runSSHFollow()
            } else if args.contains("--ssh-files-ui") {
                code = await runSSHFilesUI()
            } else if args.contains("--ssh-files") {
                code = await runSSHFiles()
            } else if args.contains("--context-fill") {
                code = await runContextFill()
            } else if args.contains("--command-finished") {
                code = await runCommandFinished()
            } else if args.contains("--status-extras") {
                code = await runStatusExtras()
            } else if args.contains("--attention") {
                code = await runAttention()
            } else if args.contains("--power") {
                code = await runPower()
            } else if args.contains("--settings") {
                code = await runSettings()
            } else if args.contains("--icon-build") {
                code = runIconBuild()
            } else if let i = args.firstIndex(of: "--icon-shots") {
                code = await runIconShots(i + 1 < args.count ? URL(fileURLWithPath: args[i + 1]) : nil)
            } else if let i = args.firstIndex(of: "--gallery-shots"), i + 1 < args.count {
                code = await runGalleryShots(URL(fileURLWithPath: args[i + 1]))
            } else if let i = args.firstIndex(of: "--settings-shots"), i + 1 < args.count {
                code = await runSettingsShots(URL(fileURLWithPath: args[i + 1]))
            } else if let i = args.firstIndex(of: "--cmux-real"), i + 1 < args.count {
                code = await runCmuxReal(URL(fileURLWithPath: args[i + 1]))
            } else if let i = args.firstIndex(of: "--dashboard-shots"), i + 1 < args.count {
                code = await runDashboardShots(URL(fileURLWithPath: args[i + 1]))
            } else if args.contains("--dashboard") {
                code = await runDashboard()
            } else if let i = args.firstIndex(of: "--agent-setup-shots"), i + 1 < args.count {
                code = await runAgentSetupShots(URL(fileURLWithPath: args[i + 1]))
            } else if let i = args.firstIndex(of: "--agent-setup-parity"), i + 1 < args.count {
                code = await runAgentSetupParity(args[i + 1])
            } else if args.contains("--agent-setup") {
                code = await runAgentSetup()
            } else if let i = args.firstIndex(of: "--inspector-shots"), i + 1 < args.count {
                code = await runInspectorShots(URL(fileURLWithPath: args[i + 1]))
            } else if args.contains("--inspector") {
                code = await runInspector()
            } else if args.contains("--theme") {
                code = await runTheme()
            } else if let i = args.firstIndex(of: "--theme-shots"), i + 1 < args.count {
                code = await runThemeShots(URL(fileURLWithPath: args[i + 1]))
            } else if args.contains("--bell") {
                code = await runBell()
            } else if let i = args.firstIndex(of: "--bell-shots"), i + 1 < args.count {
                code = await runBellShots(URL(fileURLWithPath: args[i + 1]))
            } else if let i = args.firstIndex(of: "--row-shots"), i + 1 < args.count {
                code = runRowShots(URL(fileURLWithPath: args[i + 1]))
            } else if args.contains("--sidebar") {
                code = await runSidebar()
            } else if args.contains("--new-workspace-dir-restore") {
                code = await runNewWorkspaceDirRestore()
            } else if args.contains("--new-workspace-dir") {
                code = await runNewWorkspaceDir()
            } else if args.contains("--pane-tabs-restore") {
                code = await runPaneTabsRestore()
            } else if args.contains("--pane-tabs") {
                code = await runPaneTabs()
            } else if args.contains("--zoom-clear-reorder") {
                code = await runZoomClearReorder()
            } else if args.contains("--esc-idle") {
                code = await runEscIdle()
            } else if args.contains("--titlebar") {
                code = await runTitlebar()
            } else if args.contains("--latency") {
                code = await runLatency()
            } else if args.contains("--big") {
                code = await runBigTranscript()
            } else if args.contains("--restore") {
                code = await runRestore()
            } else if let i = args.firstIndex(of: "--readme"), i + 1 < args.count {
                code = await runReadme(URL(fileURLWithPath: args[i + 1]))
            } else if let i = args.firstIndex(of: "--hero"), i + 1 < args.count {
                code = await runHero(URL(fileURLWithPath: args[i + 1]), light: args.contains("--light"))
            } else if let i = args.firstIndex(of: "--readme-light"), i + 1 < args.count {
                code = await runReadmeLight(URL(fileURLWithPath: args[i + 1]))
            } else if let i = args.firstIndex(of: "--feedback-shots"), i + 1 < args.count {
                code = await runFeedbackShots(URL(fileURLWithPath: args[i + 1]))
            } else if let i = args.firstIndex(of: "--status-extras-shots"), i + 1 < args.count {
                code = await runStatusExtrasShots(URL(fileURLWithPath: args[i + 1]))
            } else if let i = args.firstIndex(of: "--polish-shots"), i + 1 < args.count {
                code = await runPolishShots(URL(fileURLWithPath: args[i + 1]))
            } else if let i = args.firstIndex(of: "--screenshots"), i + 1 < args.count {
                code = await runScreenshots(URL(fileURLWithPath: args[i + 1]))
            } else if let bad = args.dropFirst().first(where: { $0.hasPrefix("--") }) {
                // A typo must not silently run the whole default pass.
                FileHandle.standardError.write(Data(("bratty-apptest: unknown flag \(bad)\nmodes: " + modeNames + "\n(see the header of main.swift)\n").utf8))
                code = 2
            } else {
                code = await runMain()
            }
            fflush(stdout)
            _exit(code)
        }
    }
}

/// Every dispatched mode, for the unknown-flag message. Keep in step with the chain above.
let modeNames = """
    --agent-manager --agent-setup --agent-setup-parity --agent-setup-shots --agent-sync --dashboard --dashboard-shots --agents --attention --bell --bell-shots --big --browser --browser-shots --browser-ssh --cmux-real --codex --codex-real --content-shots \
    --codex-real-restore --codex-restore --command-finished --compat --context-fill --contrast --contrast-cost --contrast-matrix --e2e --e2e-bench \
    --e2e-hover --e2e-running --editor-shots --esc-idle --feedback-shots --files-page --files-page-shots --gallery-shots --gpu-idle --hero --icon-build --icon-shots --images --inspector --inspector-shots \
    --latency --new-workspace-dir --new-workspace-dir-restore --newuser --pane-tabs --pane-tabs-restore --parity \
    --polish-shots --power --readme --readme-light --real-window --regressions --remote-files-shots --restore --rewind \
    --row-shots --screenshots --scrollback --scrollback-restore --security --settings --settings-shots --side-panel --side-panel-shots --sidebar \
    --ssh-editor --ssh-files --ssh-files-ui --ssh-follow --status-extras --status-extras-shots --theme --theme-shots --titlebar --tmux --updater --web-extensions \
    --zoom-clear-reorder (no flag: the main pass)
    """

let delegate = Delegate()
app.delegate = delegate
app.run()
