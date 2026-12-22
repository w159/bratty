import AppKit
@testable import BrattyUI

// `bratty-apptest --context-fill`: a synthetic Claude transcript bound to a pane gives the pane
// contextTokens and model (when the turn list is refreshed), `bratty list` rows carry them, and the
// sidebar's second line shows "142k ctx" with no percentage.

@MainActor
func runContextFill() async -> Int32 {
    let r = Report()
    let c = makeController()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-ctxfill-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // Shape copied from Core/Tests/BrattyTranscriptTests/ContextAccountingTests.swift (synthetic).
    func asst(_ uuid: String, _ parent: String, id: String, model: String, input: Int, read: Int, create: Int, out: Int) -> String {
        #"{"parentUuid":"\#(parent)","isSidechain":false,"sessionId":"S","type":"assistant","message":{"id":"\#(id)","model":"\#(model)","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":\#(create),"cache_read_input_tokens":\#(read),"output_tokens":\#(out)}},"uuid":"\#(uuid)","timestamp":"2026-01-01T00:00:00Z"}"# + "\n"
    }
    let user0 = #"{"parentUuid":null,"isSidechain":false,"sessionId":"S","type":"user","message":{"role":"user","content":"p0"},"uuid":"u0","timestamp":"2026-01-01T00:00:00Z","turnOrigin":"human"}"# + "\n"
    let path = dir.appendingPathComponent("s.jsonl").path
    // Latest request: 2 + 142_000 + 300 = 142_302 tokens.
    try? (user0 + asst("a1", "u0", id: "m1", model: "model-a", input: 1, read: 100, create: 10, out: 5)
          + asst("a2", "a1", id: "m2", model: "model-b", input: 2, read: 142_000, create: 300, out: 9))
        .write(toFile: path, atomically: true, encoding: .utf8)

    r.section = "context fill"
    let ws = c.newWorkspace(select: false)
    let p = ws.panes[0]
    func row() -> [String: Any]? {
        let rows = (c.handleControl(["cmd": "list", "pane": p.id])["workspaces"] as? [[String: Any]])?.first?["panes"] as? [[String: Any]]
        return rows?.first
    }
    r.check("before a transcript: no contextTokens, model or exit on the pane or the list row",
            p.contextTokens == nil && p.model == nil && row()?["contextTokens"] == nil && row()?["model"] == nil
                && row()?["exit"] == nil && row()?["exitAgeSeconds"] == nil, "\(String(describing: row()))")
    r.check("contextLabel: 142302 -> \"142k ctx\", 850 -> \"850 ctx\", nil and 0 -> nil",
            Pane.contextLabel(142_302) == "142k ctx" && Pane.contextLabel(850) == "850 ctx"
                && Pane.contextLabel(nil) == nil && Pane.contextLabel(0) == nil)

    p.claudeSessionID = "S"
    p.transcriptPath = path
    _ = await c.loadTurns(p)
    r.check("after loadTurns: contextTokens is the latest request (142302), model the latest model",
            p.contextTokens == 142_302 && p.model == "model-b", "\(String(describing: p.contextTokens)) \(String(describing: p.model))")

    let listed = row()
    r.check("list row: contextTokens and model", listed?["contextTokens"] as? Int == 142_302 && listed?["model"] as? String == "model-b",
            "\(String(describing: listed))")
    r.check("list row: existing keys are still there", ["id", "title", "cwd", "state", "focused", "claude", "agent", "session", "workspaceTitle"]
        .allSatisfy { listed?[$0] != nil }, "\(String(describing: listed?.keys.sorted()))")
    r.check("list row: no exit keys before a command finished, and no ssh key (dropped: it cost a process lookup per pane)",
            listed?["exit"] == nil && listed?["exitAgeSeconds"] == nil && listed?["ssh"] == nil)

    p.lastCommandExit = 2
    p.lastCommandFinishedAt = Date().addingTimeInterval(-5)
    let after = row()
    r.check("list row: exit 2 and exitAgeSeconds about 5 once a command finished",
            after?["exit"] as? Int == 2 && (after?["exitAgeSeconds"] as? Int).map { (5...8).contains($0) } == true, "\(String(describing: after))")

    // Sidebar second line: running, then done.
    hookEvent(c, p, "UserPromptSubmit", session: "S", transcript: path, ["prompt": "x"])
    let running = ws.rowDetail(now: Date())
    r.check("sidebar detail, running: the age slot says \"142k ctx\", no percent sign",
            running?.age == "142k ctx" && !(running?.age ?? "").contains("%"), "\(String(describing: running))")
    hookEvent(c, p, "Stop", session: "S", transcript: path, ["last_assistant_message": "done"])
    let done = ws.rowDetail(now: Date().addingTimeInterval(240))
    r.check("sidebar detail, done: \"<age> · 142k ctx\" after the age", (done?.age ?? "").hasSuffix(" · 142k ctx") && (done?.age ?? "").hasPrefix("4m"),
            "\(String(describing: done))")

    // Settings > "Warn at": at or above the threshold the row's context part is flagged (the sidebar colors it).
    let warnWas = Pane.contextWarnAt, tokensWas = p.contextTokens
    defer { Pane.contextWarnAt = warnWas; p.contextTokens = tokensWas }
    func warns(_ tokens: Int, at threshold: Int) -> Bool? {
        c.setContextWarnAt(threshold)
        p.contextTokens = tokens
        return ws.rowDetail(now: Date().addingTimeInterval(240))?.contextWarn
    }
    r.check("context warning at 150k: 149k is normal, 150k and 151k warn",
            warns(149_000, at: 150_000) == false && warns(150_000, at: 150_000) == true && warns(151_000, at: 150_000) == true)
    r.check("context warning: 100k, 200k and 500k thresholds follow the setting",
            warns(120_000, at: 100_000) == true && warns(120_000, at: 200_000) == false && warns(499_000, at: 500_000) == false
            && warns(500_000, at: 500_000) == true)
    r.check("context warning: Off never warns, even at 900k", warns(900_000, at: 0) == false)
    r.check("context warning: the label text is unchanged (142k ctx) and stays in the age slot",
            warns(142_302, at: 100_000) == true && ws.rowDetail(now: Date().addingTimeInterval(240))?.age?.hasSuffix(" · 142k ctx") == true)
    c.setContextWarnAt(0)

    // A compaction clears the fill: the row and the list lose the key.
    let boundary = #"{"parentUuid":null,"logicalParentUuid":"a2","isSidechain":false,"sessionId":"S","type":"system","subtype":"compact_boundary","content":"Conversation compacted","uuid":"c0","timestamp":"2026-01-01T00:00:00Z"}"# + "\n"
    if let h = FileHandle(forWritingAtPath: path) {
        h.seekToEndOfFile(); h.write(Data(boundary.utf8)); try? h.close()
    }
    _ = await c.loadTurns(p)
    r.check("after a compaction: contextTokens is nil and the list row omits it", p.contextTokens == nil && row()?["contextTokens"] == nil,
            "\(String(describing: p.contextTokens))")

    // A Stop refreshes the fill by itself: no loadTurns, hover or CLI read in between.
    let ws2 = c.newWorkspace(select: false)
    let p2 = ws2.panes[0]
    let path2 = dir.appendingPathComponent("s2.jsonl").path
    try? (user0 + asst("a1", "u0", id: "m1", model: "model-c", input: 3, read: 50_000, create: 7, out: 5))
        .write(toFile: path2, atomically: true, encoding: .utf8)
    hookEvent(c, p2, "Stop", session: "S", transcript: path2, ["last_assistant_message": "done"])
    let filled = await waitFor(BrattyController.titleDebounce + 4) { p2.contextTokens != nil }
    r.check("after a Stop (no hover, no CLI read): contextTokens and model update", filled && p2.contextTokens == 50_010 && p2.model == "model-c",
            "\(String(describing: p2.contextTokens)) \(String(describing: p2.model))")
    return r.failed == 0 ? 0 : 1
}
