import AppKit
import BrattyAgents
import SwiftUI
@testable import BrattyUI

// `bratty-apptest --agent-sync`: the sync view over a temp HOME and fake `codex` and `omp` that
// record their arguments. No real agent file is read and no real CLI runs.

@MainActor
func runAgentSync() async -> Int32 {
    let r = Report()
    r.section = "agent-sync"
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("bratty-agentsync-" + UUID().uuidString)
    defer { try? fm.removeItem(at: home) }
    let secret = "SUPERSECRETVALUE"
    func write(_ rel: String, _ text: String) {
        let f = home.appendingPathComponent(rel)
        try? fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: f, atomically: true, encoding: .utf8)
    }
    let argvFile = home.path + "/argv.txt"
    func fake(_ name: String, exit: Int) {
        write("bin/" + name, "#!/bin/sh\necho \"\(name) $*\" >> '\(argvFile)'\nexit \(exit)\n")
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.path + "/bin/" + name)
    }
    func argv() -> String { (try? String(contentsOfFile: argvFile, encoding: .utf8)) ?? "" }
    write(".claude.json", #"{"mcpServers": {"one": {"command": "srv", "env": {"API_KEY": "\#(secret)"}}}}"#)
    fake("codex", exit: 0)
    fake("omp", exit: 0)

    let model = AgentSyncModel(environment: ["HOME": home.path, "PATH": home.path + "/bin"])
    model.reload()
    r.check("offered", model.offered(.mcp).map(\.name) == ["one"])
    model.targets = [.codex, .omp]
    model.chosen = [.mcp("one")]
    model.settingKey = "theme"
    model.settingValue = "dark"
    model.preview()
    // Settings first (codex: its config file; omp: its command), then the server per target.
    let steps = model.plan?.steps ?? []
    r.check("preview", steps.map(\.target) == [.codex, .omp, .codex, .omp], String(describing: steps.map(\.summary)))
    r.check("replace is off by default", !model.replaceExisting)
    r.check("secret not in plan", !String(describing: model.plan).contains(secret))
    r.check("env name listed", model.plan?.gaps.contains { $0.contains("API_KEY") } == true)
    r.check("nothing runs on preview", argv().isEmpty && !fm.fileExists(atPath: home.path + "/.omp/agent/mcp.json"))

    let view = NSHostingView(rootView: AgentSyncView(model: model).frame(width: 640, height: 650))
    view.frame = NSRect(x: 0, y: 0, width: 640, height: 650)
    let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    await sleepMs(200)
    view.layoutSubtreeIfNeeded()
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    if let rep { view.cacheDisplay(in: view.bounds, to: rep) }
    r.check("view renders", (rep?.pixelsWide ?? 0) >= 640)
    window.close()

    // Showing the view reloads the source, which drops the preview.
    model.preview()
    await model.apply()
    r.check("argv", argv() == "omp config set theme dark\ncodex mcp add one -- srv\n", argv())
    r.check("omp file written", fm.fileExists(atPath: home.path + "/.omp/agent/mcp.json"))
    r.check("all done", model.outcome?.done.count == 4 && model.outcome?.failure == nil, model.report ?? "")

    model.settingKey = ""
    try? fm.removeItem(atPath: argvFile)
    try? fm.removeItem(atPath: home.path + "/.omp/agent/mcp.json")
    fake("codex", exit: 3)
    model.preview()
    await model.apply()
    r.check("stops at first failure", model.outcome?.done.isEmpty == true && model.outcome?.notRun.count == 1
        && argv() == "codex mcp add one -- srv\n" && !fm.fileExists(atPath: home.path + "/.omp/agent/mcp.json"),
        model.report ?? "")
    r.check("report", model.report?.contains("exit 3") == true)

    // An edit through a link out of ~/.omp waits for its own confirmation.
    fake("codex", exit: 0)
    write("elsewhere/mcp.json", "{}")
    try? fm.createSymbolicLink(atPath: home.path + "/.omp/agent/mcp.json",
                               withDestinationPath: home.path + "/elsewhere/mcp.json")
    func elsewhere() -> String { (try? String(contentsOfFile: home.path + "/elsewhere/mcp.json", encoding: .utf8)) ?? "" }
    model.preview()
    r.check("outside path listed", model.outsidePaths.count == 1
            && model.outsidePaths.first?.hasSuffix("/elsewhere/mcp.json") == true, "\(model.outsidePaths)")
    await model.apply()
    r.check("first confirmation writes nothing", model.confirmingOutside && model.outcome == nil && elsewhere() == "{}")
    await model.apply(allowOutside: true)
    r.check("second confirmation writes", model.outcome?.failure == nil && elsewhere().contains("one"), model.report ?? "")

    print("agent-sync: \(r.passed) passed, \(r.failed) failed")
    return r.failed == 0 ? 0 : 1
}
