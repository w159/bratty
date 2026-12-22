import AppKit
@testable import LmuxUI

// `lmux-apptest --tmux`: the parser, the poller and the menu; with tmux installed, attribution and
// Watch on a private server (`-L lmux-test-PID` under its own TMUX_TMPDIR). No other server is
// queried or changed; the test kills only its own.

@MainActor
func runTmux() async -> Int32 {
    let r = Report()
    tmuxParser(r)
    let base = URL(fileURLWithPath: "/private/tmp/lmux-t\(getpid())")
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: base) }
    await tmuxPolling(r, base)
    await tmuxSockets(r, base)
    let c = makeController()
    if let tmux = TmuxMonitor.findTmux() {
        await tmuxServer(r, c, tmux: tmux, base: base)
    } else {
        print("SKIP  [tmux server] tmux is not installed")
    }
    return finish(r, c)
}

@MainActor
private func tmuxParser(_ r: Report) {
    r.section = "tmux parser"
    let sep = TmuxStatus.makeSeparator()
    func record(_ f: [String]) -> String { f.map { sep + $0 }.joined() }
    let hostile = "a|b\u{1b}]0;x\u{7}\u{202e}; rm -rf ~ $(id) 'q'"
    let good = record(["41", "$1", "@2", "%3", "0", "", "1000", "0", "1", "1", "zsh", hostile, "w\tn", "|:fake:|$9"])
    let dead = record(["41", "$1", "@2", "%4", "1", "7", "1000", "0", "1", "0", "make", "s", "w", "t"])
    let bad = record(["41", "name", "@2", "%5", "0", "", "1", "0", "1", "1", "c", "s", "w", "t"])
    let panes = TmuxStatus.parse([good, dead, bad, "junk", ""].joined(separator: "\n"), separator: sep)
    r.check("two records, the one with a non-id target and junk dropped", panes.map(\.pane) == ["%3", "%4"], "\(panes.map(\.pane))")
    r.check("hostile name: control and bidi characters gone, the rest kept",
            panes.first?.sessionName == "a|b]0;x; rm -rf ~ $(id) 'q'", panes.first?.sessionName ?? "nil")
    r.check("tab stripped, a title that looks like a separator is just text",
            panes.first?.windowName == "wn" && panes.first?.title == "|:fake:|$9")
    r.check("dead pane with its exit status", panes.last?.dead == true && panes.last?.exitStatus == 7)
    r.check("no server / stale socket", TmuxStatus.isNoServer("no server running on /x")
            && TmuxStatus.isNoServer("error connecting to /x (Connection refused)") && !TmuxStatus.isNoServer(""))
    r.check("environment: set, removed, unknown",
            TmuxStatus.paneID(environment: "LMUX_PANE_ID=ab\n") == .some("ab")
            && TmuxStatus.paneID(environment: "-LMUX_PANE_ID\n") == .some(nil)
            && TmuxStatus.paneID(environment: "unknown variable: LMUX_PANE_ID") == nil)
    r.check("shell quoting", TmuxMonitor.commandLine(["a b", "it's", "$1"]) == "'a b' 'it'\\''s' '$1'")
    r.check("headless watches no directory", TmuxMonitor.defaultDirectories(["LMUX_HEADLESS": "1"]).isEmpty)
}

/// A unix socket file nobody listens on.
private func staleSocket(_ path: String) {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8.prefix($0.count - 1)) }
    _ = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    close(fd)
}

@MainActor
private func tmuxPolling(_ r: Report, _ base: URL) async {
    r.section = "tmux polling"
    let dir = base.appendingPathComponent("fake")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    chmod(dir.path, 0o700)
    let log = base.appendingPathComponent("calls").path
    let fake = base.appendingPathComponent("faketmux").path
    try? "#!/bin/sh\necho x >> '\(log)'\nexec /bin/sleep 10\n".write(toFile: fake, atomically: true, encoding: .utf8)
    chmod(fake, 0o755)
    func calls() -> Int { ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").count }

    let m = TmuxMonitor(directories: [dir.path], tmux: fake)
    FileManager.default.createFile(atPath: dir.appendingPathComponent("plainfile").path, contents: Data())
    m.sync(shown: true, relaxed: false)
    r.check("polls every 5 s", m.interval == 5, "\(String(describing: m.interval))")
    m.tick()
    await sleepMs(400)
    r.check("no socket starts no process", calls() == 0 && m.idle, "\(calls())")
    m.sync(shown: true, relaxed: true)
    r.check("relaxed: every 30 s", m.interval == 30)
    m.sync(shown: false, relaxed: false)
    r.check("window hidden: no polling", m.interval == nil)
    m.sync(shown: true, relaxed: false, enabled: false)
    staleSocket(dir.appendingPathComponent("s").path)
    m.tick()
    await sleepMs(300)
    r.check("setting off: no polling, no process", m.interval == nil && calls() == 0)
    m.sync(shown: true, relaxed: false)
    let start = Date()
    m.tick()
    m.tick()
    _ = await waitFor(5) { m.idle }
    let took = Date().timeIntervalSince(start)
    r.check("one call in flight per socket", calls() == 1, "\(calls())")
    r.check("a hung tmux is killed after 2 s", m.idle && took < 4 * ciSlow, String(format: "%.1f s", took))
    m.stop()
}

/// Which sockets are trusted, and when a silent one is asked again. Uses what `tmuxPolling` left.
@MainActor
private func tmuxSockets(_ r: Report, _ base: URL) async {
    r.section = "tmux sockets"
    let dir = base.appendingPathComponent("fake")
    let log = base.appendingPathComponent("calls").path
    let fake = base.appendingPathComponent("faketmux").path
    func calls() -> Int { ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").count }

    let path = dir.appendingPathComponent("s").path
    r.check("a private directory's socket is used", TmuxMonitor.sockets(in: [dir.path]) == [path])
    r.check("another user's directory is not", TmuxMonitor.sockets(in: [dir.path], user: getuid() + 1).isEmpty)
    for mode: mode_t in [0o750, 0o705, 0o770, 0o701] {
        chmod(dir.path, mode)
        r.check("a directory of mode \(String(mode, radix: 8)) is not used", TmuxMonitor.sockets(in: [dir.path]).isEmpty)
    }
    chmod(dir.path, 0o700)
    let link = base.appendingPathComponent("link").path
    try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: dir.path)
    r.check("a linked directory is not used", TmuxMonitor.sockets(in: [link]).isEmpty)

    try? "#!/bin/sh\necho x >> '\(log)'\necho 'no server running on x'\nexit 1\n"
        .write(toFile: fake, atomically: true, encoding: .utf8)
    chmod(fake, 0o755)
    try? FileManager.default.removeItem(atPath: log)
    let quiet = TmuxMonitor(directories: [dir.path], tmux: fake)
    func poll() async {
        quiet.tick()
        _ = await waitFor(5) { quiet.idle }
    }
    await poll()
    await poll()
    r.check("a socket with no server is asked once", calls() == 1, "\(calls())")
    try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: path)
    await poll()
    await poll()
    r.check("and once more after its date changes", calls() == 2, "\(calls())")
}

@MainActor
private func tmuxServer(_ r: Report, _ c: LmuxController, tmux: String, base: URL) async {
    r.section = "tmux server"
    let label = "lmux-test-\(getpid())"
    @discardableResult
    func t(_ args: [String], pane: String? = nil) async -> (status: Int32, out: String, err: String) {
        var e = ["TMUX_TMPDIR": base.path, "TMUX": ""]
        if let pane { e["LMUX_PANE_ID"] = pane }
        // (env -u: a session made "outside lmux" must not inherit the harness's own)
        let prefix = pane == nil ? ["-u", "LMUX_PANE_ID"] : []
        return await runProcess("/usr/bin/env", prefix + [tmux, "-f", "/dev/null", "-L", label] + args, env: e)
    }
    let wsA = c.model.selected!
    let wsB = c.newWorkspace(select: false)
    let a = wsA.panes[0], b = wsB.panes[0]
    for p in [a, b] { _ = await sinks.waitReady(p.id) }

    // The server starts from pane A, before lmux has seen it.
    let first = await t(["new-session", "-d", "-s", "early", "-x", "100", "-y", "30"], pane: a.id)
    r.check("private server started", first.status == 0, first.err)
    let m = TmuxMonitor(directories: [base.appendingPathComponent("tmux-\(getuid())").path], tmux: tmux)
    var closed: Set<String> = []
    var moved: [String: String] = [:]
    m.workspaceOf = { id in closed.contains(id) ? nil : moved[id] ?? c.pane(id: id)?.workspace?.id }
    func poll() async { m.tick(); _ = await waitFor(5) { m.idle } }
    func named(_ name: String) -> TmuxSession? { m.sessions.first { $0.name == name } }

    await poll()
    r.check("a session from before is attributed by the server's environment, as probably",
            named("early")?.owner == TmuxOwner(paneID: a.id, probably: true), "\(String(describing: named("early")?.owner))")
    await t(["new-session", "-d", "-s", "from-b", "-x", "100", "-y", "30"], pane: b.id)
    await t(["new-session", "-d", "-s", "from-a", "-x", "100", "-y", "30"], pane: a.id)
    await t(["new-session", "-d", "-s", "outside", "-x", "100", "-y", "30"])
    await poll()
    r.check("two panes, two sessions, each its own creator",
            named("from-a")?.owner == TmuxOwner(paneID: a.id) && named("from-b")?.owner == TmuxOwner(paneID: b.id),
            "\(m.sessions.map { ($0.name, $0.owner.paneID ?? "-") })")
    r.check("a session made outside lmux has no owner", named("outside")?.owner == TmuxOwner(),
            "\(String(describing: named("outside")?.owner))")
    let option = await t(["show-options", "-gv", "update-environment"])
    let again = TmuxMonitor(directories: m.directories, tmux: tmux)
    again.tick()
    _ = await waitFor(5) { again.idle }
    let option2 = await t(["show-options", "-gv", "update-environment"])
    r.check("LMUX_PANE_ID added to update-environment once",
            option2.out.split(separator: "\n").filter { $0 == "LMUX_PANE_ID" }.count == 1 && option.out == option2.out, option2.out)
    r.check("line for workspace B", m.line(workspace: wsB.id) == "tmux: 1 session, 1 pane", m.line(workspace: wsB.id) ?? "nil")
    r.check("unowned", m.unowned(open: [wsA.id, wsB.id]).map(\.name) == ["outside"])
    moved[b.id] = wsA.id
    r.check("a moved pane's session follows it", m.sessions(in: wsA.id).contains { $0.name == "from-b" })
    moved = [:]
    _ = m.sessions(in: wsB.id)
    closed = [b.id]
    r.check("a closed pane keeps the last workspace", m.sessions(in: wsB.id).map(\.name) == ["from-b"])
    closed = []

    // Watch: a real client in a split.
    guard let session = named("from-b"), let argv = m.watchArguments(session) else { r.check("watch argv", false); await t(["kill-server"]); return }
    r.check("watch argv", argv == [tmux, "-S", session.socket, "attach", "-E", "-f", "read-only,ignore-size", "-t", session.sessionID], "\(argv)")
    let size = ["display-message", "-p", "-t", session.sessionID, "#{window_width}x#{window_height}"]
    // Waits for `count` clients, then returns their flags.
    func clients(_ count: Int) async -> [String] {
        var flags: [String] = []
        for _ in 0..<100 where flags.count < count {
            await sleepMs(100)
            flags = await t(["list-clients", "-F", "#{client_flags}"]).out.split(separator: "\n").map(String.init)
        }
        await sleepMs(500)
        return flags
    }
    func windowSize() async -> String { await t(size).out.trimmingCharacters(in: .whitespacesAndNewlines) }
    let detached = await windowSize()
    let watcher = c.split(a, .right, program: TmuxMonitor.commandLine(argv))
    let flags = await clients(1)
    let alone = await windowSize()
    r.check("the watcher is read-only and ignores size",
            flags.count == 1 && flags.allSatisfy { $0.contains("read-only") && $0.contains("ignore-size") }, "\(flags)")
    r.check("a watcher alone resizes a detached session, as the menu says", !alone.isEmpty && detached != alone, "\(detached) -> \(alone)")
    guard let attach = m.attachArguments(session) else { r.check("attach argv", false); await t(["kill-server"]); return }
    let attached = c.split(a, .down, program: TmuxMonitor.commandLine(attach))
    _ = await clients(2)
    let before = await windowSize()
    // Splits `a` again: the attached client's pane keeps its size.
    let second = c.split(a, .right, program: TmuxMonitor.commandLine(argv))
    let three = await clients(3)
    let after = await windowSize()
    r.check("watching beside another client leaves the window size", three.count == 3 && before == after && !before.isEmpty,
            "\(before) -> \(after) \(three)")
    let env = await t(["show-environment", "-t", session.sessionID, "LMUX_PANE_ID"]).out
    r.check("watching from pane A keeps the recorded pane", env.contains(b.id), env)
    _ = (watcher, attached, second)

    let items = TmuxMenu.items(m.sessions(in: wsB.id), monitor: m) { _ in }
    r.check("menu: one item per session with Watch and Attach",
            items.count == 1 && items.first?.submenu?.items.map(\.title) == ["Watch (resizes if no one else is attached)", "Attach"])

    await t(["kill-session", "-t", session.sessionID])
    await poll()
    r.check("a vanished pane counts as done", m.line(workspace: wsB.id) == "tmux: 0 sessions, 0 panes, 1 done",
            m.line(workspace: wsB.id) ?? "nil")
    m.acknowledge(workspace: wsB.id)
    r.check("seen: the line goes", m.line(workspace: wsB.id) == nil)
    await t(["kill-server"])
    await poll()
    r.check("server gone: no sessions", m.sessions.isEmpty, "\(m.sessions.map(\.name))")
}
