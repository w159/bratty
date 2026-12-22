import AppKit
import BrattyTerminal
@testable import BrattyUI

// `bratty-apptest --power`: the power state (app active, Low Power Mode, thermal state, window
// shown) turns the sidebar's Core Animation loops off and on, the row tick relaxes to 5 s, the
// tick skips process lookups for an unchanged foreground group, and a burst of libghostty
// wakeups queues one tick.

@MainActor
func runPower() async -> Int32 {
    let r = Report()
    let c = makeController()
    c.assumeAppActive = true
    c.reduceMotionOverride = false
    var now = Date()
    c.attentionClock = { now }
    c.updatePulseMotion()
    r.section = "power"
    let home = c.model.selected!
    let run = c.newWorkspace(select: false), idle = c.newWorkspace(select: false)
    for w in [run, idle] { _ = await sinks.waitReady(w.panes[0].id) }
    // One row spins (running), one breathes (finished, left unattended past the 3 minute delay).
    hookEvent(c, run.panes[0], "SessionStart", session: "p-run")
    hookEvent(c, run.panes[0], "UserPromptSubmit", session: "p-run", ["prompt": "x"])
    hookEvent(c, idle.panes[0], "SessionStart", session: "p-idle")
    hookEvent(c, idle.panes[0], "UserPromptSubmit", session: "p-idle", ["prompt": "x"])
    hookEvent(c, idle.panes[0], "Stop", session: "p-idle", ["last_assistant_message": "done"])
    _ = await waitFor(2) { idle.panes[0].attentionSince != nil }
    now = now.addingTimeInterval(200)
    c.updateAttention()
    await sleepMs(200)
    r.check("baseline: one spinner and one breathing glyph",
            spinningViews(c) == 1 && pulsingViews(c) == 1, "spin \(spinningViews(c)) pulse \(pulsingViews(c))")
    r.check("baseline: row tick every 1 s", c.rowTickInterval == 1 && !c.powerState.relaxed, "\(c.rowTickInterval)")

    func settle() async { c.powerChanged(); await sleepMs(200) }
    func still(_ what: String) {
        r.check("\(what): no animation, row tick every 5 s",
                spinningViews(c) == 0 && pulsingViews(c) == 0 && !c.model.pulseMotion && c.powerState.relaxed
                && c.rowTickInterval == 5, "spin \(spinningViews(c)) pulse \(pulsingViews(c)) every \(c.rowTickInterval)")
    }
    func moving(_ what: String) {
        r.check("\(what): animations and the 1 s tick are back",
                spinningViews(c) == 1 && pulsingViews(c) == 1 && c.rowTickInterval == 1,
                "spin \(spinningViews(c)) pulse \(pulsingViews(c)) every \(c.rowTickInterval)")
    }

    c.appActiveOverride = false
    await settle()
    still("app inactive")
    c.appActiveOverride = nil
    await settle()
    moving("app active again")

    c.lowPowerOverride = true
    await settle()
    still("Low Power Mode")
    c.lowPowerOverride = nil
    await settle()
    moving("Low Power Mode off")

    c.thermalOverride = .serious
    await settle()
    still("thermal serious")
    c.thermalOverride = .fair
    await settle()
    moving("thermal fair")
    c.thermalOverride = nil

    c.windowShownOverride = false
    c.syncOcclusion()
    await sleepMs(200)
    r.check("window hidden: no animation, no row tick",
            spinningViews(c) == 0 && pulsingViews(c) == 0 && c.rowTick == nil)
    c.windowShownOverride = nil
    c.syncOcclusion()
    await sleepMs(200)
    moving("window shown again")

    // The same foreground group as at the last tick: no process lookup.
    c.select(home)
    c.refreshRows()
    let before = c.rowLookups
    c.refreshRows()
    c.refreshRows()
    r.check("two ticks with unchanged panes do no process lookup", c.rowLookups == before, "\(c.rowLookups - before) lookups")
    r.check("the first tick did look", before > 0, "\(before)")
    // `exec vim` keeps the group but retitles the pane: look again; then quiet again.
    let homePane = home.panes[0]
    homePane.title = "vim"
    c.refreshRows()
    r.check("a changed pane title makes the next tick look", c.rowLookups == before + 1, "\(c.rowLookups - before)")
    c.refreshRows()
    r.check("then quiet again", c.rowLookups == before + 1, "\(c.rowLookups - before)")
    homePane.cwd = "/tmp"
    c.refreshRows()
    r.check("a changed cwd makes the next tick look", c.rowLookups == before + 2, "\(c.rowLookups - before)")

    // Wakeups: a burst (main blocked meanwhile, so none can run in between) queues one tick.
    let rt = c.runtime
    let ud = Unmanaged.passUnretained(rt).toOpaque()
    let udBits = UInt(bitPattern: ud)  // (an integer crosses into the worker threads; the pointer does not)
    let t0 = rt.ticks
    DispatchQueue.concurrentPerform(iterations: 500) { _ in GhosttyRuntime.wakeup(UnsafeMutableRawPointer(bitPattern: udBits)) }
    await sleepMs(300)
    let burst = rt.ticks - t0
    // (main is held by the burst, so ticks queued meanwhile are one per run-loop pass: a handful at most)
    r.check("500 wakeups from worker threads coalesce into 1 to 50 ticks", burst >= 1 && burst <= 50, "\(burst) ticks")
    let t1 = rt.ticks
    GhosttyRuntime.wakeup(ud)
    await sleepMs(200)
    r.check("a wakeup after the tick always produces another tick", rt.ticks == t1 + 1, "\(rt.ticks - t1)")
    r.check("no tick left pending", !rt.tickPending.withLock { $0 })

    await redrawCaps(c, r)
    await drawRateChecks(c, r)

    return finish(r, c)
}

// Settings > "Background redraw rate": the interval a pane that is not focused, and one while relaxed,
// reports for each choice; switching the setting changes a pane that is already open.
@MainActor
private func drawRateChecks(_ c: BrattyController, _ r: Report) async {
    r.section = "redraw rate setting"
    let was = c.settings.drawRate
    defer { c.setDrawRate(was) }
    r.check("redraw rate: Balanced is the default", was == .balanced, "\(was)")
    let ws = c.newWorkspace(select: false)
    let s = ws.panes[0].surface
    _ = await sinks.waitReady(ws.panes[0].id)
    c.appActiveOverride = false
    c.powerChanged()  // (relaxed: the app is in the background)
    c.setDrawRate(.balanced)
    r.check("redraw rate: Balanced, relaxed pane 1000 ms", s.relaxedDraw && s.drawInterval == 1000, "\(s.drawInterval)")
    c.appActiveOverride = nil
    c.powerChanged()
    for (rate, unfocused, relaxed) in [(DrawRate.full, UInt32(0), UInt32(0)), (.balanced, 250, 1000), (.saving, 500, 2000)] {
        c.setDrawRate(rate)  // (the open pane follows at once)
        let u = s.drawInterval
        s.relaxedDraw = true
        let rl = s.drawInterval
        s.relaxedDraw = false
        r.check("redraw rate: \(rate): unfocused \(unfocused) ms, relaxed \(relaxed) ms (open pane follows the switch)",
                !s.relaxedDraw && u == unfocused && rl == relaxed && s.drawRate == rate, "\(u) / \(rl)")
    }
    c.appActiveOverride = false
    c.powerChanged()
    c.setDrawRate(.saving)
    let pane2 = c.newWorkspace(select: false).panes[0]
    r.check("redraw rate: a pane opened after the switch has the new rate (relaxed 2000 ms)",
            pane2.surface.drawRate == .saving && pane2.surface.drawInterval == 2000, "\(pane2.surface.drawInterval)")
    c.appActiveOverride = nil
    c.powerChanged()
}

// Redraw caps: a program that rewrites one line 20 times a second for 5 s (output appended to a
// file a `tail -f` pane shows; echo on, so a typed key shows too). Typing into the pane draws at once
// for the next second, so the count starts after that. Focused pane of an active app: not capped.
// Unfocused: about 4 frames a second. Relaxed: 1 a second. Each time the last line printed is on
// screen within 1.5 s after the output stops.
@MainActor
private func redrawCaps(_ c: BrattyController, _ r: Report) async {
    let state = URL(fileURLWithPath: env["BRATTY_STATE_DIR"]!)
    let prog = state.appendingPathComponent("power-pane.sh")
    try? """
    #!/bin/sh
    f="$BRATTY_SINK_DIR/$BRATTY_PANE_ID.out"
    : > "$f"
    stty echo
    touch "$BRATTY_SINK_DIR/$BRATTY_PANE_ID.ready"
    exec tail -f "$f"
    """.write(to: prog, atomically: true, encoding: .utf8)
    chmod(prog.path, 0o755)
    let ws = c.newWorkspace(program: prog.path)
    let p = ws.panes[0]
    let s = p.surface
    _ = await sinks.waitReady(p.id)
    r.section = "power: redraw caps"
    func emit(_ text: String) {
        let f = sinks.dir.appendingPathComponent("\(p.id).out")
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
    }
    var frames = 0
    s.onFrame = { frames += 1 }
    emit("start\n")
    await sleepMs(500)

    func burst(_ what: String, focused: Bool, relaxed: Bool, range: ClosedRange<Int>) async {
        c.appActiveOverride = relaxed ? false : nil
        c.powerChanged()
        s.focusDidChange(focused)
        await sleepMs(1500)
        let f0 = frames
        for i in 0..<60 { emit("LINE \(i)\n"); await sleepMs(50) }   // 3 s at 20 a second
        let n = frames - f0
        emit("LINE END\n")
        r.check("\(what): \(n) frames in 3 s of 20 lines a second (want \(range))", range.contains(n), "\(n)")
        let shown = await waitFor(1.5) { screenText(p).contains("LINE END") }
        r.check("\(what): the last line is on screen within 1.5 s after the output stops", shown, screenText(p))
    }
    await burst("focused pane, app active", focused: true, relaxed: false, range: 30...400)
    await burst("unfocused pane", focused: false, relaxed: false, range: 1...16)
    await burst("relaxed (app in the background)", focused: true, relaxed: true, range: 1...6)

    // A key typed into a throttled pane shows at once: type 40 ms after the pane drew a line; the
    // next draw is at most 150 ms later (the cap alone would hold the echo back about 200 ms).
    c.appActiveOverride = nil
    c.powerChanged()
    s.focusDidChange(false)
    await sleepMs(1500)
    // Scrolling and clicking lift the cap the same way. A pointer event changes nothing on screen
    // here, so the line printed with it is what must show at once.
    func lateAfter(_ input: () -> Void) async -> Double {
        var late = 0.0
        for i in 0..<3 {
            let f = frames
            emit("TICK \(i)\n")
            _ = await waitFor(2) { frames > f }
            await sleepMs(40)
            let f1 = frames, t0 = Date()
            input()
            let drew = await waitFor(1) { frames > f1 }
            late = max(late, drew ? Date().timeIntervalSince(t0) * 1000 : 1000)
            await sleepMs(1500)
        }
        return late
    }
    let keyLate = await lateAfter { s.insertText("q", replacementRange: NSRange(location: NSNotFound, length: 0)) }
    r.check("a key typed into a throttled pane draws within 150 ms", keyLate < 150, "\(Int(keyLate)) ms")
    let wheel = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 8, wheel2: 0, wheel3: 0)!)!
    let scrollLate = await lateAfter { s.scrollWheel(with: wheel); emit("SCROLL\n") }
    r.check("a scroll in a throttled pane draws within 150 ms", scrollLate < 150, "\(Int(scrollLate)) ms")
    func click(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: 5, y: 5), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    let clickLate = await lateAfter { s.mouseDown(with: click(.leftMouseDown)); emit("CLICK\n"); s.mouseUp(with: click(.leftMouseUp)) }
    r.check("a mouse click in a throttled pane draws within 150 ms", clickLate < 150, "\(Int(clickLate)) ms")
    s.onFrame = nil

    // A pane created while the app is relaxed starts capped (not only after the next power change).
    c.appActiveOverride = false
    c.powerChanged()
    let ws2 = c.newWorkspace(program: prog.path)
    let p2 = ws2.panes[0]
    _ = await sinks.waitReady(p2.id)
    r.check("a pane created while relaxed is relaxed", p2.surface.relaxedDraw && p2.surface.drawInterval == 1000,
            "\(p2.surface.drawInterval) ms")
    var frames2 = 0
    p2.surface.onFrame = { frames2 += 1 }
    await sleepMs(1500)
    let g0 = frames2
    for i in 0..<60 {
        let f = sinks.dir.appendingPathComponent("\(p2.id).out")
        if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(Data("LINE \(i)\n".utf8)); try? h.close() }
        await sleepMs(50)
    }
    r.check("a pane created while relaxed: \(frames2 - g0) frames in 3 s of 20 lines a second (want 1...6)",
            (1...6).contains(frames2 - g0), "\(frames2 - g0)")
    p2.surface.onFrame = nil
    c.appActiveOverride = nil
    c.powerChanged()
}
