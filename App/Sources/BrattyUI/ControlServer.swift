import AppKit
import Foundation
import BrattyHooks
import BrattyTranscript

/// The `bratty` CLI socket. One JSON request line per connection, one JSON
/// response line back:
///
///   {"cmd":"new-workspace","cwd":"/x","command":"make test","background":true} -> {"ok":true,"workspace":"..","pane":".."}
///   {"cmd":"send","pane":"<id>","text":"ls\n","token":"..","paste":true} -> {"ok":true,"state":"idle"}
///     (paste: the text goes in as one paste; a trailing newline is cut off it and Return pressed once after)
///   {"cmd":"list","pane":"<id>"} -> {"ok":true,"workspaces":[..]} (that pane's row only; no such pane is an error)
///     (list answers any same-user process, metadata only. token = the caller's BRATTY_PANE_NONCE;
///      send: inside a pane, only that pane may be the target (allowCrossPaneSend lifts it); without a
///      valid token only with `allowExternalSend`, which also gates `new-workspace` and `new-tab` with a command)
///   {"cmd":"notify","text":"..","title":"..","pane":"<id>"}     -> {"ok":true}
///   {"cmd":"read","pane":"<id>","lines":50} -> {"ok":true,"lines":[..],"total":N} (the pane's last lines, plain text)
///   {"cmd":"turns","pane":"<id>","all":false} / {"cmd":"reply","pane":"<id>","turn":N} / {"cmd":"history","query":"..","limit":10}
///     (the transcript index and History: answered later like `wait`. read, turns, reply and history need a
///      valid pane token, else `allowExternalSend`, like `send`; a token holder reads any pane.
///      `wait` answers the state to anyone; its reply text follows the same rule, else "replyWithheld":true)
///   {"cmd":"split","pane":"<id>","dir":"right","command":"..","background":true} -> {"ok":true,"workspace":"..","pane":".."}
///   {"cmd":"close","pane":"<id>","force":true} / {"cmd":"focus","pane":"<id>"} / {"cmd":"rename","pane":"<id>","title":".."}
///     (split, close, focus, rename: no valid token needs allowExternalSend; a token holder acting on
///      a pane other than its own needs allowCrossPaneSend; close refuses a pane whose agent is
///      running or needs input unless force)
///   {"cmd":"wait","target":"<pane or workspace id>","until":"done"} -> {"ok":true,"state":"done",..}
///     (answered when the target gets there: the connection stays open until then, see Wait.swift;
///      the client keeps it open both ways: an EOF, even a half-close after the request, ends the
///      wait unanswered; Bratty quitting answers {"ok":true,"gone":true})
///
/// Runs on the main queue: requests are tiny and touch UI state. Only same-uid peers are served,
/// at most `maxClients` at a time (and `maxWaiting` waits), and a request over 1 MB is dropped as
/// soon as it is read.
public final class ControlServer {
    let path: String
    private let handle: ([String: Any]) -> [String: Any]
    /// `wait`: the request and its reply, answered later; returns what to do if the client leaves first.
    var handleWait: (([String: Any], @escaping ([String: Any]) -> Void) -> () -> Void)?
    private var listenFD: Int32 = -1
    private var listenSource: DispatchSourceRead?
    private var clients: [Int32: (DispatchSourceRead, Data)] = [:]
    /// Connections whose `wait` isn't answered yet, and what ends that wait when they hang up.
    private var waiting: [Int32: (src: DispatchSourceRead, cancel: () -> Void)] = [:]
    private let maxRequestBytes = 1 << 20
    private let maxClients = 32
    private let maxWaiting = 64

    public enum StartError: Error { case alreadyRunning }

    public init(path: String, handle: @escaping ([String: Any]) -> [String: Any]) {
        self.path = path
        self.handle = handle
    }

    public func start() throws {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            throw NSError(domain: "bratty", code: 1, userInfo: [NSLocalizedDescriptionKey: "socket path too long"])
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes); $0[bytes.count] = 0 }
        var st = stat()
        if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK {
            // A live server answers: that's another Bratty. Only a stale socket is replaced.
            if let live = Self.connect(path) {
                close(live)
                throw StartError.alreadyRunning
            }
            unlink(path)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        let rc = HookSocket.bindPrivately(fd, &addr)
        guard rc == 0, listen(fd, 16) == 0 else {
            let e = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: e) ?? .EIO)
        }
        chmod(path, 0o600)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        src.setEventHandler { [weak self] in self?.acceptAll(fd) }
        src.setCancelHandler { close(fd) }
        src.resume()
        listenFD = fd
        listenSource = src
    }

    static func connect(_ path: String) -> Int32? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes); $0[bytes.count] = 0 }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        if rc != 0 { close(fd); return nil }
        return fd
    }

    /// A second launch: ask the running instance to come forward. True if one answered.
    /// Call off the main thread of the running app (tests) — it blocks up to 2s.
    public static func handOff(path: String) -> Bool {
        guard let fd = connect(path) else { return false }
        defer { close(fd) }
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let line = Array("{\"cmd\":\"activate\"}\n".utf8)
        guard write(fd, line, line.count) == line.count else { return false }
        var buf = [UInt8](repeating: 0, count: 256)
        let n = Darwin.read(fd, &buf, buf.count)
        return n > 0 && String(decoding: buf[0..<n], as: UTF8.self).contains("\"ok\":true")
    }

    /// The whole response, however large (`bratty list` with many panes is more than the socket
    /// buffer): sent without blocking the caller (`fd` is already O_NONBLOCK from `acceptAll`) —
    /// readiness-driven writes on `queue`, resumed each time the socket becomes writable again.
    /// Bounded by an overall 2s deadline, so a client that connects and never reads can't hang
    /// the app; `done` runs on `queue` exactly once, when the write finishes, fails, or times out.
    static func writeAll(_ fd: Int32, _ data: Data, queue: DispatchQueue = .main, done: @escaping () -> Void) {
        let src = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        var offset = 0
        var finished = false
        let finish = {
            guard !finished else { return }
            finished = true
            src.cancel()
            done()
        }
        src.setEventHandler {
            data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
                guard let base = buf.baseAddress else { return finish() }
                while offset < buf.count {
                    let n = write(fd, base + offset, buf.count - offset)
                    if n > 0 { offset += n; continue }
                    if n < 0, errno == EINTR { continue }
                    if n < 0, errno == EAGAIN { return }  // not writable yet: wait for the next event
                    return finish()  // n == 0 (peer gone), or a real error: give up
                }
                finish()
            }
        }
        src.setCancelHandler {}
        src.resume()
        queue.asyncAfter(deadline: .now() + 2, execute: finish)
    }

    func stop() {
        listenSource?.cancel()
        listenSource = nil
        for (_, c) in clients { c.0.cancel() }
        clients.removeAll()
        // Waits still open get their answer (Bratty quit: the target is gone), written right away:
        // the process is about to end, a few bytes into an empty socket buffer don't block.
        let gone = Data("{\"ok\":true,\"gone\":true}\n".utf8)
        for (fd, w) in waiting {
            _ = gone.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            w.cancel()
            w.src.cancel()
        }
        waiting.removeAll()
        if listenFD >= 0 { unlink(path) }
        listenFD = -1
    }

    private func acceptAll(_ lfd: Int32) {
        while true {
            let cfd = accept(lfd, nil, nil)
            if cfd < 0 { return }
            guard clients.count < maxClients, HookSocket.peerIsSameUser(cfd) else { close(cfd); continue }
            var one: Int32 = 1
            setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(cfd, F_SETFL, fcntl(cfd, F_GETFL) | O_NONBLOCK)
            let src = DispatchSource.makeReadSource(fileDescriptor: cfd, queue: .main)
            src.setEventHandler { [weak self] in self?.read(cfd) }
            src.setCancelHandler { close(cfd) }
            clients[cfd] = (src, Data())
            src.resume()
        }
    }

    static func respond(_ fd: Int32, _ response: [String: Any], done: @escaping () -> Void) {
        var out = (try? JSONSerialization.data(withJSONObject: response)) ?? Data("{\"ok\":false}".utf8)
        out.append(0x0A)
        writeAll(fd, out, done: done)
    }

    private func answerWait(_ fd: Int32, _ response: [String: Any]) {
        guard let w = waiting.removeValue(forKey: fd) else { return }
        // Done reading: the read source is held still (a hung-up client's EOF would keep it firing
        // until the answer is out), then cancelled (closing the descriptor) once it's written.
        w.src.suspend()
        Self.respond(fd, response) {
            w.src.resume()
            w.src.cancel()
        }
    }

    /// A waiting client's connection is readable: anything it sends is read and dropped; its EOF
    /// (it hung up: its timeout, Ctrl-C) ends the wait unanswered.
    private func readWaiting(_ fd: Int32) {
        var sink = [UInt8](repeating: 0, count: 4096)
        var n = 0
        repeat { n = sink.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) } } while n > 0
        guard n == 0 || (errno != EAGAIN && errno != EINTR), let w = waiting.removeValue(forKey: fd) else { return }
        w.cancel()
        w.src.cancel()
    }

    private func read(_ fd: Int32) {
        guard case (let src, var buf)? = clients[fd] else {
            // Answered already (the response may still be going out): anything more the client
            // sends is discarded, so the read source doesn't keep firing on unread bytes.
            var sink = [UInt8](repeating: 0, count: 16 * 1024)
            while sink.withUnsafeMutableBytes({ Darwin.read(fd, $0.baseAddress, $0.count) }) > 0 {}
            return
        }
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        var eof = false
        var tooBig = false
        while true {
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                let from = buf.endIndex
                buf.append(chunk, count: n)
                if buf[from...].contains(0x0A) { break }  // one request per connection: the rest is not read
                // Checked per read: a client can't make the app buffer more than the cap.
                if buf.count > maxRequestBytes { tooBig = true; break }
                continue
            }
            if n == 0 || (errno != EAGAIN && errno != EINTR) { eof = true }
            break
        }
        if tooBig {
            src.cancel()
            clients[fd] = nil
            return
        }
        if let nl = buf.firstIndex(of: 0x0A) ?? (eof && !buf.isEmpty ? buf.endIndex : nil) {
            let line = buf[buf.startIndex..<nl]
            var response: [String: Any]
            if var obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                // Who is asking (the kernel says, the client can't): pid of the peer process.
                var pid: pid_t = 0
                var len = socklen_t(MemoryLayout<pid_t>.size)
                obj["_peerpid"] = getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0 ? Int(pid) : 0
                if ["wait", "turns", "reply", "history"].contains(obj["cmd"] as? String ?? ""), let handleWait {
                    clients[fd] = nil
                    guard waiting.count < maxWaiting else {
                        return Self.respond(fd, ["ok": false, "error": "too many waits"]) { src.cancel() }
                    }
                    // Until answered, the connection is only read for the client hanging up.
                    waiting[fd] = (src, {})
                    src.setEventHandler { [weak self] in self?.readWaiting(fd) }
                    let cancel = handleWait(obj) { [weak self] r in self?.answerWait(fd, r) }
                    if waiting[fd] != nil { waiting[fd]?.cancel = cancel }
                    return
                }
                response = handle(obj)
            } else {
                response = ["ok": false, "error": "malformed request"]
            }
            // Stop treating `fd` as a client right away (so a stray further read is a no-op);
            // `src` (and so `fd`, closed by its cancel handler) is kept alive by `writeAll`'s
            // completion closure until the async write finishes or its 2s deadline passes —
            // never by blocking this thread.
            clients[fd] = nil
            Self.respond(fd, response) { src.cancel() }
            return
        }
        if eof || buf.count > 1 << 20 {
            src.cancel()
            clients[fd] = nil
        } else {
            clients[fd] = (src, buf)
        }
    }
}

extension BrattyController {
    /// `turns`, `reply` and `history`: they await the transcript index or the History index, so they
    /// answer later (the `wait` path). Returns a cancel for a client that left first.
    func startRead(_ req: [String: Any], reply: @escaping ([String: Any]) -> Void) -> () -> Void {
        let cmd = req["cmd"] as? String ?? ""
        if let denied = readDenied(req) { reply(denied); return {} }
        var target: Pane?
        if cmd != "history" {
            let id = req["pane"] as? String ?? ""
            guard let p = pane(id: id) else { reply(["ok": false, "error": "no such pane: \(id)"]); return {} }
            target = p
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            if let p = target {
                let turns = await loadTurns(p)
                if cmd == "turns" {
                    let shown = req["all"] as? Bool == true ? turns : Array(turns.suffix(50))
                    return reply(["ok": true, "total": turns.count, "turns": shown.map { t in
                        ["index": t.index, "uuid": t.uuid, "hasReply": t.hasReply,
                         "prompt": String(t.prompt.prefix(80)).replacingOccurrences(of: "\n", with: " ")] as [String: Any]
                    }])
                }
                // Not copyOriginal: no clipboard, no toast. Codex's last reply is what its Stop reported.
                var text: String?
                var turn: TranscriptIndex.Turn?
                if let i = req["turn"] as? Int {
                    guard let t = turns.first(where: { $0.index == i }) else { return reply(["ok": false, "error": "no such turn: \(i)"]) }
                    turn = t
                } else if p.runsCodex, let last = p.lastReply, !last.isEmpty {
                    text = last
                } else {
                    turn = turns.last { $0.hasReply }
                }
                if text == nil { text = await replyText(p, turn) }
                guard let text else { return reply(["ok": false, "error": "no reply yet"]) }
                return reply(["ok": true, "turn": turn?.index ?? turns.last?.index ?? 0, "reply": text])
            }
            guard let q = (req["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty else {
                return reply(["ok": false, "error": "history needs a query"])
            }
            let limit = min(max(req["limit"] as? Int ?? 10, 1), 50)
            // One request at a time: the panel's own model runs the search, and its field is put back after.
            guard !historyBusy else { return reply(["ok": false, "error": "history search busy, retry"]) }
            historyBusy = true
            let before = history.query
            defer { historyBusy = false; history.query = before }
            if !history.started { await history.refresh() }
            await history.search(q)
            var seen = Set<String>()
            let hits = history.hits.filter { seen.insert($0.session.id).inserted }.prefix(limit).map { h in
                ["id": h.session.id, "agent": h.session.agent.rawValue, "cwd": h.session.cwd ?? "",
                 "updated": h.session.updatedAt.map { ISO8601DateFormatter().string(from: $0) } ?? "",
                 "snippet": String(h.snippet.prefix(120))] as [String: Any]
            }
            reply(["ok": true, "hits": Array(hits)])
        }
        return { task.cancel() }
    }
}

extension BrattyController {
    /// False only when another Bratty already serves this socket.
    func startControlServer() -> Bool {
        let server = ControlServer(path: paths.controlSocket) { [weak self] req in
            MainActor.assumeIsolated { self?.handleControl(req) ?? ["ok": false, "error": "app is gone"] }
        }
        server.handleWait = { [weak self] req, reply in
            MainActor.assumeIsolated {
                (req["cmd"] as? String == "wait" ? self?.startWait(req, reply: reply) : self?.startRead(req, reply: reply)) ?? {}
            }
        }
        do {
            try server.start()
            controlServer = server
        } catch ControlServer.StartError.alreadyRunning {
            NSLog("bratty: another Bratty is running on %@", paths.controlSocket)
            return false
        } catch {
            NSLog("bratty: control socket not started: %@", "\(error)")
        }
        return true
    }

    static func externalOff(_ what: String) -> String {
        "\(what) from outside a pane is off (Settings > General > "
            + "Allow other apps to send input to Bratty, or defaults write io.github.w159.bratty allowExternalSend -bool true)"
    }
    static let externalSendOff = externalOff("typing into Bratty")
    static let crossPaneOff = "acting on another pane from inside Bratty is off (defaults write io.github.w159.bratty allowCrossPaneSend -bool true)"

    /// `read`, `turns`, `reply`, `history`: pane text and conversations. The caller rule `send` has:
    /// a valid pane token, else only with `allowExternalSend`. A token holder may read any pane.
    func readDenied(_ req: [String: Any]) -> [String: Any]? {
        pane(token: req["token"] as? String) == nil && !allowExternalSend
            ? ["ok": false, "error": Self.externalOff("reading pane text and history")] : nil
    }

    /// `close`, `focus`, `rename`: `send`'s gates for acting on a pane (outside Bratty only with
    /// `allowExternalSend`; another pane's token holder only with `allowCrossPaneSend`).
    func actDenied(_ req: [String: Any], on p: Pane) -> [String: Any]? {
        if pane(token: req["token"] as? String) == nil, !allowExternalSend {
            return ["ok": false, "error": Self.externalOff("acting on a pane")]
        }
        if let caller = callerPane(token: req["token"] as? String, peerPID: req["_peerpid"] as? Int), caller !== p, !allowCrossPaneSend {
            return ["ok": false, "error": Self.crossPaneOff]
        }
        return nil
    }

    public func handleControl(_ req: [String: Any]) -> [String: Any] {
        switch req["cmd"] as? String {
        case "new-workspace":
            let cwd = (req["cwd"] as? String).map { ($0 as NSString).expandingTildeInPath }
            if let cwd, !FileManager.default.fileExists(atPath: cwd) {
                return ["ok": false, "error": "no such directory: \(cwd)"]
            }
            let command = req["command"] as? String
            if command != nil, pane(token: req["token"] as? String) == nil, !allowExternalSend {
                return ["ok": false, "error": Self.externalSendOff]
            }
            // `background`: the row just appears; the user's view and focus stay where they are.
            let ws = newWorkspace(cwd: cwd, command: command, select: req["background"] as? Bool != true)
            return ["ok": true, "workspace": ws.id, "pane": ws.focusedPane?.id ?? ""]
        case "new-tab":
            // A tab in the given pane, else the calling one, else the focused one.
            let named = req["pane"] as? String
            guard let target = named.map({ self.pane(id: $0) }) ?? pane(token: req["token"] as? String) ?? model.selected?.focusedPane else {
                return ["ok": false, "error": "no such pane: \(named ?? "")"]
            }
            let command = req["command"] as? String
            if command != nil, pane(token: req["token"] as? String) == nil, !allowExternalSend {
                return ["ok": false, "error": Self.externalSendOff]
            }
            // `bratty new-tab` stays local: a script sends its own commands to the tab it asked for.
            guard let tab = newTab(target, command: command, select: req["background"] as? Bool != true,
                                   followSSH: false) else {
                return ["ok": false, "error": "no such pane: \(target.id)"]
            }
            return ["ok": true, "workspace": tab.workspace?.id ?? "", "pane": tab.id]
        case "list":
            // `pane`: only that pane's row (and the workspace holding it).
            let only = req["pane"] as? String
            if let only, pane(id: only) == nil { return ["ok": false, "error": "no such pane: \(only)"] }
            return ["ok": true, "workspaces": model.workspaces.filter { ws in only == nil || ws.terminalPanes.contains { $0.id == only } }.map { ws in
                ["id": ws.id, "title": ws.title, "selected": ws.id == model.selectedID,
                 "panes": ws.terminalPanes.filter { only == nil || $0.id == only }.map { p in
                     var e: [String: Any] = ["id": p.id, "title": p.headerTitle, "cwd": p.cwd ?? "", "state": p.display.stateName,
                                             "focused": ws.focusedPane === p, "claude": p.runsClaude,
                                             "agent": p.agentName ?? "", "session": p.claudeSessionID ?? "",
                                             "workspaceTitle": ws.title]
                     // Keys appear only when known: context fill and model (Claude transcript), the last
                     // finished command.
                     if let t = p.contextTokens { e["contextTokens"] = t }
                     if let m = p.model { e["model"] = m }
                     if let x = p.lastCommandExit, let at = p.lastCommandFinishedAt {
                         e["exit"] = x
                         e["exitAgeSeconds"] = max(0, Int(Date().timeIntervalSince(at)))
                     }
                     // One of several tabs of a pane: its place (1-based) and whether it's the one shown.
                     let tabs = ws.root.find(p)?.tabs.filter { $0.content == nil } ?? []
                     if let leaf = ws.root.find(p), leaf.hasTabs, let i = tabs.firstIndex(where: { $0 === p }) {
                         e["tab"] = i + 1
                         e["tabs"] = tabs.count
                         e["tabShown"] = leaf.shownTab === p
                     }
                     return e
                 }] as [String: Any]
            }]
        case "split":
            let named = req["pane"] as? String
            guard let target = named.map({ self.pane(id: $0) }) ?? pane(token: req["token"] as? String) ?? model.selected?.focusedPane else {
                return ["ok": false, "error": "no such pane: \(named ?? "")"]
            }
            let dirs: [String: SplitDirection] = ["right": .right, "down": .down, "left": .left, "up": .up]
            guard let dir = dirs[req["dir"] as? String ?? "right"] else {
                return ["ok": false, "error": "--dir is right, down, left or up"]
            }
            // Like close/focus/rename: outside a pane only with allowExternalSend, another pane's only with allowCrossPaneSend.
            if let denied = actDenied(req, on: target) { return denied }
            let command = req["command"] as? String
            guard let made = split(target, dir, followSSH: false, command: command) else {
                return ["ok": false, "error": "no such pane: \(target.id)"]
            }
            if req["background"] as? Bool == true, let ws = target.workspace {  // (the user's focus stays where it was)
                if ws === model.selected { focus(target) } else { ws.focusedPane = target }
            }
            return ["ok": true, "workspace": made.workspace?.id ?? "", "pane": made.id]
        case "close", "focus", "rename":
            guard let id = req["pane"] as? String, let p = pane(id: id) else {
                return ["ok": false, "error": "no such pane: \(req["pane"] as? String ?? "")"]
            }
            if let denied = actDenied(req, on: p) { return denied }
            switch req["cmd"] as? String {
            case "close":
                // closePane has no confirmation of its own: a pane whose agent is working is closed only on purpose.
                if ["running", "needs input"].contains(p.display.stateName), req["force"] as? Bool != true {
                    return ["ok": false, "error": "pane \(id) has an agent that is \(p.display.stateName); bratty close \(id) --force closes it anyway"]
                }
                closePane(p)
            case "focus": focus(p)
            default:
                guard let title = req["title"] as? String else { return ["ok": false, "error": "rename needs a title"] }
                renamePane(p, to: title)
            }
            return ["ok": true]
        case "read":
            if let denied = readDenied(req) { return denied }
            guard let id = req["pane"] as? String, let p = pane(id: id) else {
                return ["ok": false, "error": "no such pane: \(req["pane"] as? String ?? "")"]
            }
            let n = min(max(req["lines"] as? Int ?? 50, 1), Scrollback.maxLines)
            // The reader and filter saved scrollback uses: no escape sequences, trailing blank lines gone.
            // Only the rows asked for plus one screen (its blank rows below the cursor are trimmed away).
            let screen = p.surface.scrollbar.map { Int($0.len) } ?? Scrollback.maxLines
            let text = Scrollback.trim(Scrollback.sanitize(p.surface.screenText(rows: min(n + screen, Scrollback.maxLines))))
            let all = text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            return ["ok": true, "lines": Array(all.suffix(n)), "total": all.count]
        case "activate":
            activationRequests += 1
            reopenWindow()
            return ["ok": true]
        case "send":
            guard let pane = req["pane"] as? String, let text = req["text"] as? String else {
                return ["ok": false, "error": "send needs pane and text"]
            }
            switch send(text: text, toPane: pane, token: req["token"] as? String, peerPID: req["_peerpid"] as? Int,
                        paste: req["paste"] as? Bool == true) {
            case .sent: return ["ok": true, "state": self.pane(id: pane)?.display.stateName ?? "idle"]
            case .noSuchPane: return ["ok": false, "error": "no such pane: \(pane)"]
            case .crossPaneDenied:
                return ["ok": false, "error": "sending to another pane from inside Bratty is off "
                        + "(defaults write io.github.w159.bratty allowCrossPaneSend -bool true)"]
            case .externalDenied:
                return ["ok": false, "error": Self.externalSendOff]
            case .paneBusy:
                return ["ok": false, "error": "that pane is busy rewinding Claude Code; try again in a moment"]
            }
        case "notify":
            guard let text = req["text"] as? String else { return ["ok": false, "error": "notify needs text"] }
            // The calling pane is the one its token names; BRATTY_PANE_ID alone is only a hint.
            let from = callerPane(token: req["token"] as? String, peerPID: req["_peerpid"] as? Int)?.id ?? (req["pane"] as? String)
            notify(text: text, title: req["title"] as? String, paneID: from)
            return ["ok": true]
        default:
            return ["ok": false, "error": "unknown command"]
        }
    }
}
