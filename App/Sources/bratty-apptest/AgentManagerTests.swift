import AppKit
import BrattyAgents
import SwiftUI
@testable import BrattyUI

// `bratty-apptest --agent-manager`: the Agents view over a temp HOME and a fake `claude` that records
// its arguments. No real agent file is read and no real CLI runs.

@MainActor
func runAgentManager() async -> Int32 {
    let r = Report()
    r.section = "agent-manager"
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("bratty-agentmgr-" + UUID().uuidString)
    defer { try? fm.removeItem(at: home) }
    let secret = "SUPERSECRETVALUE"
    func write(_ rel: String, _ text: String) {
        let f = home.appendingPathComponent(rel)
        try? fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: f, atomically: true, encoding: .utf8)
    }
    write(".claude.json", #"{"mcpServers": {"one": {"command": "x", "env": {"API_KEY": "\#(secret)"}}}}"#)
    write(".claude/settings.json", #"{"enabledPlugins": {"p@m": true}}"#)
    write("repo/osprey.json", "{}")
    write("repo/skills/shared/SKILL.md", "x")
    try? fm.createSymbolicLink(atPath: home.path + "/.claude/skills", withDestinationPath: home.path + "/repo/skills")
    let argvFile = home.path + "/argv.txt"
    write("bin/claude", "#!/bin/sh\nprintf '%s\\n' \"$@\" > '\(argvFile)'\necho 'TOKEN=\(secret)'\n")
    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.path + "/bin/claude")

    var probes = 0
    let model = AgentManagerModel(environment: ["HOME": home.path, "PATH": home.path + "/bin"]) { probes += 1 }
    model.refresh()
    r.check("refresh probes the agents again", probes == 1)
    model.reload()
    let server = model.items(.mcp).first
    r.check("inventory", model.items(.mcp).count == 1 && model.items(.plugin).count == 1 && model.items(.skill).count == 1)
    r.check("secret not in model", !String(describing: model.inventory).contains(secret))
    r.check("server can be removed", server.map(model.canRemove) == true)
    r.check("osprey skill badged", model.items(.skill).first.map { model.badges($0).contains("managed by osprey") } == true)
    model.search = "p@m"
    r.check("search", model.items(.plugin).count == 1 && model.items(.mcp).isEmpty)
    model.search = ""

    model.request(.setPlugin(name: "p@m", enabled: false))
    if let pending = model.pending { await model.confirm(pending) }
    r.check("output masked", model.result?.contains("TOKEN=***") == true && model.result?.contains(secret) == false)
    try? fm.removeItem(atPath: argvFile)

    if let server { model.remove(server) }
    r.check("command shown first", model.plan?.steps.map(\.summary) == ["claude: claude mcp remove --scope user one"])
    r.check("nothing runs before confirmation", !fm.fileExists(atPath: argvFile))
    // Another of the three models is applying: nothing else starts.
    AgentActivity.shared.running = true
    r.check("apply is off while another one runs", model.running && !model.canApply)
    AgentActivity.shared.running = false
    await model.apply()
    let argv = (try? String(contentsOfFile: argvFile, encoding: .utf8)) ?? ""
    r.check("argv", argv == "mcp\nremove\n--scope\nuser\none\n", argv)

    model.newName = "two"
    model.newTarget = "srv"
    model.requestAdd()
    r.check("claude add says it starts by itself",
            model.plan?.gaps.contains { $0.contains("by itself at its next start") } == true, "\(model.plan?.gaps ?? [])")
    model.plan = nil

    func read(_ rel: String) -> String { (try? String(contentsOfFile: home.path + "/" + rel, encoding: .utf8)) ?? "" }
    try? fm.removeItem(atPath: argvFile)
    model.plugin(.update, "p@m")
    r.check("plugin preview", model.plan?.steps.map(\.summary) == ["claude: claude plugin update --scope user p@m"]
            && !fm.fileExists(atPath: argvFile), "\(model.plan?.steps.map(\.summary) ?? [])")
    await model.apply()
    r.check("plugin argv", read("argv.txt") == "plugin\nupdate\n--scope\nuser\np@m\n", read("argv.txt"))

    model.open(.addHook)
    model.fieldName = "Stop"
    model.fieldBody = "say done"
    model.submit()
    r.check("hook preview shows the command", model.plan?.steps.first?.summary.contains("say done") == true
            && model.plan?.steps.first?.summary.contains("by itself") == true && !read(".claude/settings.json").contains("say done"))
    await model.apply()
    r.check("hook added and listed", model.hooks.map(\.command) == ["say done"], model.result ?? "")

    model.open(.setting)
    model.fieldName = "model"
    model.fieldText = "opus"
    model.submit()
    await model.apply()
    let written = (try? JSONSerialization.jsonObject(with: Data(read(".claude/settings.json").utf8))) as? [String: Any]
    r.check("setting written", written?["model"] as? String == "opus"
            && model.result?.contains("model: not set -> \"opus\"") == true, model.result ?? "")

    model.agent = .omp
    model.newName = "local"
    model.newTarget = "srv --port 1"
    model.requestAdd()
    await model.apply()
    r.check("omp server added", model.items(.mcp).map(\.name) == ["local"] && model.items(.mcp).allSatisfy(model.canRemove),
            model.result ?? "")
    model.open(.editMCP("local"))
    r.check("edit prefilled", model.fieldText == "srv --port 1", model.fieldText)
    model.fieldText = "srv2"
    model.submit()
    await model.apply()
    r.check("omp server edited", read(".omp/agent/mcp.json").contains("srv2"), model.result ?? "")
    if let server = model.items(.mcp).first { model.remove(server) }
    await model.apply()
    r.check("omp server removed", model.items(.mcp).isEmpty, model.result ?? "")
    model.agent = .pi
    model.plugin(.install, "x")
    r.check("pi runs nothing", model.plan?.steps.isEmpty == true && model.plan?.gaps.count == 1, "\(model.plan?.gaps ?? [])")
    model.plan = nil
    model.agent = .claude

    let view = NSHostingView(rootView: AgentManagerView(model: model).frame(width: 640, height: 650))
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

    // The whole config file inside an osprey repo: read-only.
    write("repo/claude.json", #"{"mcpServers": {"two": {}}}"#)
    try? fm.removeItem(atPath: home.path + "/.claude.json")
    try? fm.createSymbolicLink(atPath: home.path + "/.claude.json", withDestinationPath: home.path + "/repo/claude.json")
    model.reload()
    r.check("osprey server is read-only", model.items(.mcp).first.map(model.canRemove) == false && !model.canAdd)

    print("agent-manager: \(r.passed) passed, \(r.failed) failed")
    return r.failed == 0 ? 0 : 1
}
