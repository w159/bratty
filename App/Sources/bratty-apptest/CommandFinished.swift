import AppKit
@testable import BrattyUI

// `bratty-apptest --command-finished`: a program printing OSC 133 (prompt start A, command start C,
// command end D;<code>) makes libghostty report COMMAND_FINISHED, which lands on the pane as
// lastCommandExit / lastCommandDuration / lastCommandFinishedAt.

@MainActor
func runCommandFinished() async -> Int32 {
    let r = Report()
    let c = makeController()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-cf-\(getpid())")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    // A "shell" that ends two commands by hand: exit 1 after 0.3 s, then exit 0.
    let script = dir.appendingPathComponent("cf.sh")
    try? """
    #!/bin/bash
    set -m
    sleep 0.5
    printf '\\033]133;A\\007'; printf '\\033]133;C\\007'; sleep 0.3; printf '\\033]133;D;1\\007'
    sleep 1.5
    printf '\\033]133;A\\007'; printf '\\033]133;C\\007'; printf '\\033]133;D;0\\007'
    while :; do read -r x; done

    """.write(to: script, atomically: true, encoding: .utf8)
    chmod(script.path, 0o755)

    r.section = "command finished"
    let ws = c.newWorkspace(select: false, program: script.path)
    let p = ws.panes[0]
    r.check("before any command: no exit, duration or time",
            p.lastCommandExit == nil && p.lastCommandDuration == nil && p.lastCommandFinishedAt == nil)
    let before = Date()
    let first = await waitFor(5) { p.lastCommandExit != nil }
    r.check("OSC 133 D;1: exit 1 on the pane, finished just now",
            first && p.lastCommandExit == 1 && (p.lastCommandFinishedAt ?? .distantPast) >= before,
            "exit=\(String(describing: p.lastCommandExit)) at=\(String(describing: p.lastCommandFinishedAt))")
    r.check("…with a duration of about 0.3 s",
            (p.lastCommandDuration ?? -1) >= 0.2 && (p.lastCommandDuration ?? 99) < 3,
            "\(String(describing: p.lastCommandDuration))")
    let second = await waitFor(6) { p.lastCommandExit == 0 }
    r.check("OSC 133 D;0: exit 0 replaces it", second, "exit=\(String(describing: p.lastCommandExit))")
    return r.failed == 0 ? 0 : 1
}
