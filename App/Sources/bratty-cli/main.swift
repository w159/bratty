// bratty: tiny CLI for a running Bratty app (bundled as Bratty.app/Contents/Resources/bin/bratty,
// which is on PATH inside Bratty panes).
//
//   bratty new-workspace [--cwd DIR] [--cmd CMD] [--background]   (--background: not selected, the view stays)
//   bratty new-tab [--pane ID] [--cmd CMD] [--background]   (a tab in that pane; default: this one, else the focused one)
//   bratty send [--pane ID] [--paste] [--json] TEXT   ("\n" in TEXT presses Return, also \r \t \e \xHH; default pane: $BRATTY_PANE_ID;
//                                   --paste: one paste, a trailing newline then pressed as Return; --json: the pane's state after)
//   bratty notify [--title T] TEXT    (attributed to $BRATTY_PANE_ID when run inside a pane)
//   bratty list [--json] [--pane ID] [--pretty]   workspaces and panes: ids, titles, cwd, agent state (--json: one line)
//   bratty read PANE [--lines N] / turns PANE [--all] / reply PANE [--turn N] [--max-chars N] / history search QUERY [--limit N]
//                                   read another pane's output and past turns (each takes --json [--pretty])
//   bratty wait ID [--until S] [--timeout SECS] [--json] [--max-chars N] [--pretty]
//                                   block until a pane's (or workspace's) agent gets there, print it
//                                   (--timeout: else $BRATTY_WAIT_TIMEOUT, else 3600; --max-chars: cut the reply)
//
// Talks to $BRATTY_CONTROL_SOCKET, else the control socket of $BRATTY_STATE_DIR (the app's own
// rule, see BrattyPaths.socketDir), else ~/Library/Application Support/bratty/control.sock.

import Foundation

let env = ProcessInfo.processInfo.environment

let usageText = """
usage: bratty new-workspace [--cwd DIR] [--cmd CMD] [--background]
       bratty new-tab [--pane ID] [--cmd CMD] [--background]
       bratty send [--pane ID] [--paste] [--json] TEXT   (escapes: \\n \\r \\t \\e \\xHH \\\\)
       bratty notify [--title TITLE] TEXT
       bratty list [--json] [--pane ID] [--pretty]
       bratty read PANE [--lines N] [--json] [--pretty]   (last N lines of the screen and scrollback; default 50, max 2000)
       bratty turns PANE [--all] [--json] [--pretty]   (conversation turns, newest last; the last 50 unless --all)
       bratty reply PANE [--turn INDEX] [--max-chars N] [--json] [--pretty]   (the reply text of a turn; default the last)
       bratty history search QUERY [--limit N] [--json] [--pretty]   (past sessions; default 10, max 50)
       bratty wait PANE|WORKSPACE [--until idle|done|needs-you|settled|any|finished] [--timeout SECS] [--json]
                 [--max-chars N] [--pretty]
       bratty split [--pane ID] [--dir right|down|left|up] [--cmd CMD] [--background]   (prints the new pane)
       bratty close PANE [--force]   (a pane with a running agent needs --force)
       bratty focus PANE
       bratty rename PANE TITLE
       bratty --help | --version
  wait --until: settled is the default (anything but running, once newer than your last send). finished (a pane): a shell
  command ended after your last send; prints "finished exit N" (exit 0 either way; N is the command's own code).
  --timeout defaults to $BRATTY_WAIT_TIMEOUT seconds, else 3600. --json is one line; --pretty indents it.
  read, turns, reply, history, close, focus, rename: from inside a Bratty pane (or with allowExternalSend on).

"""

func usage() -> Never {
    FileHandle.standardError.write(Data(usageText.utf8))
    exit(2)
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("bratty: \(msg)\n".utf8))
    exit(failStatus)
}

/// Parses `--name value` options; returns them plus the remaining positional args.
func parse(_ args: ArraySlice<String>, options: Set<String>) -> ([String: String], [String]) {
    var opts: [String: String] = [:], rest: [String] = []
    var i = args.startIndex
    while i < args.endIndex {
        let a = args[i]
        if options.contains(a) {
            guard i + 1 < args.endIndex else { fail("\(a) needs a value") }
            opts[a] = args[i + 1]
            i += 2
        } else {
            rest.append(a)
            i += 1
        }
    }
    return (opts, rest)
}

/// `\n`, `\r`, `\t`, `\e` (ESC), `\xHH` (one byte), `\\` escapes so `bratty send "ls\n"` works from any shell.
func unescape(_ s: String) -> String {
    var out = "", it = s.makeIterator()
    while let c = it.next() {
        guard c == "\\" else { out.append(c); continue }
        switch it.next() {
        case "n": out.append("\n")
        case "r": out.append("\r")
        case "t": out.append("\t")
        case "e": out.append("\u{1b}")
        case "x":
            guard let h1 = it.next(), let h2 = it.next(), let b = UInt8(String([h1, h2]), radix: 16), (1...0x7F).contains(b) else {
                fail("\\x needs two hex digits, 01 to 7f (\\x03)")  // (text, not raw bytes: no 0x80 and up)
            }
            out.unicodeScalars.append(Unicode.Scalar(b))
        case "\\": out.append("\\")
        case let other?: out.append("\\"); out.append(other)
        case nil: out.append("\\")
        }
    }
    return out
}

/// Which pane this runs in (absent outside Bratty): Bratty only lets a pane type into itself.
/// BRATTY_PANE_NONCE (Codex can strip *TOKEN* names from what it runs); BRATTY_PANE_TOKEN for one more release.
func paneToken() -> String? {
    [env["BRATTY_PANE_NONCE"], env["BRATTY_PANE_TOKEN"]].compactMap { $0 }.first { !$0.isEmpty }
}

func socketPath() -> String {
    if let p = env["BRATTY_CONTROL_SOCKET"], !p.isEmpty { return p }
    let home = env["HOME"] ?? NSHomeDirectory()
    let state = env["BRATTY_STATE_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/Library/Application Support/bratty"
    let direct = URL(fileURLWithPath: state).appendingPathComponent("control.sock").path
    if direct.utf8.count < 100 { return direct }
    // Same as BrattyPaths.socketDir: a long state dir keeps its sockets in /tmp/bratty-<uid>/<hash>.
    var h: UInt64 = 1469598103934665603
    for b in URL(fileURLWithPath: state).standardizedFileURL.path.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
    let base = "/tmp/bratty-\(getuid())", dir = base + "/" + String(h, radix: 36)
    // Like the app: only dirs that are ours (not someone else's, not a symlink) are trusted.
    for d in [base, dir] {
        var st = stat()
        guard lstat(d, &st) == 0 else { break }  // missing: connect fails with "not running"
        guard st.st_uid == getuid(), (st.st_mode & S_IFMT) == S_IFDIR, st.st_mode & 0o077 == 0 else {
            fail("refusing \(d): not a private directory of this user")
        }
    }
    return dir + "/control.sock"
}

/// A connection to the app's control socket with `obj` sent on it.
func connectAndSend(_ obj: [String: Any]) -> Int32 {
    let path = socketPath()
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { fail("socket path too long: \(path)") }
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes); $0[bytes.count] = 0 }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { fail("socket failed") }
    let rc = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard rc == 0 else { fail("Bratty is not running (\(path))") }
    // A connection Bratty refused (too many clients) is closed before the request is written: an
    // EPIPE then, never a SIGPIPE that kills the CLI with no message.
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    var line = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    line.append(0x0A)
    _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    return fd
}

/// One response line, waiting up to `timeout` seconds for it (nil: as long as it takes).
/// nil when it didn't come in time, an empty dictionary when the app hung up without one (or
/// refused the connection: too many clients) or answered something that isn't JSON.
func readResponse(_ fd: Int32, timeout: Double?) -> [String: Any]? {
    let deadline = timeout.map { Date().addingTimeInterval($0) }
    var resp = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while true {
        // Blocked in poll(2) until the app answers: nothing runs meanwhile, here or in the app.
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ms = deadline.map { Int32(max(0, min(Double(Int32.max), $0.timeIntervalSinceNow * 1000))) } ?? -1
        let ready = poll(&p, 1, ms)
        if ready < 0, errno == EINTR { continue }
        if ready == 0 { return nil }
        let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        if n <= 0 { break }
        resp.append(buf, count: n)
        if resp.last == 0x0A { break }
    }
    return (try? JSONSerialization.jsonObject(with: resp) as? [String: Any]) ?? [:]
}

func request(_ obj: [String: Any], timeout: Double = 5) -> [String: Any] {
    let fd = connectAndSend(obj)
    defer { close(fd) }
    guard let r = readResponse(fd, timeout: timeout), !r.isEmpty else { fail("no response from Bratty") }
    return r
}

/// `--json` output: one line (an agent pays for every token), indented only with `--pretty`.
func printJSON(_ v: Any, pretty: Bool) {
    let d = (try? JSONSerialization.data(withJSONObject: v, options: pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys])) ?? Data()
    print(String(decoding: d, as: UTF8.self))
}

/// `bratty wait`: exit 0 once the target got there (its state printed, then the reply of a done
/// turn or what the row says: the question asked, the error), 1 on --timeout, 2 when Bratty says
/// the target is gone (or never was; Bratty quit), 3 for any other error (no answer at all included).
func wait(_ args: ArraySlice<String>) -> Never {
    failStatus = 3
    let (o, rest) = parse(args, options: ["--until", "--timeout", "--pane", "--max-chars"])
    let json = rest.contains("--json"), pretty = rest.contains("--pretty")
    let ids = rest.filter { $0 != "--json" && $0 != "--pretty" } + (o["--pane"].map { [$0] } ?? [])
    guard ids.count == 1, let target = ids.first else { fail("wait needs one pane or workspace id (bratty list shows them)") }
    let until = o["--until"] ?? "settled"
    guard ["idle", "done", "needs-you", "any", "settled", "finished"].contains(until) else {
        fail("--until is idle, done, needs-you, settled (the default), any or finished")
    }
    var maxChars: Int?
    if let m = o["--max-chars"] {
        guard let v = Int(m), v >= 0 else { fail("--max-chars needs a number") }
        maxChars = v
    }
    // --timeout, else $BRATTY_WAIT_TIMEOUT when it is a number of seconds, else an hour (never forever).
    var seconds = env["BRATTY_WAIT_TIMEOUT"].flatMap(Double.init).flatMap { $0 >= 0 ? $0 : nil } ?? 3600
    if let t = o["--timeout"] {
        guard let v = Double(t), v >= 0 else { fail("--timeout needs seconds") }
        seconds = v
    }
    let timeout = max(seconds, 0.05)  // (time for Bratty to answer at all: a state it's already in still counts)
    var waitReq: [String: Any] = ["cmd": "wait", "target": target, "until": until]
    if let t = paneToken() { waitReq["token"] = t }  // (the reply text is for callers Bratty trusts, like `read`)
    let fd = connectAndSend(waitReq)
    guard let r = readResponse(fd, timeout: timeout) else {
        close(fd)  // (the app sees the hang-up and forgets the wait)
        FileHandle.standardError.write(Data("bratty: timed out waiting for \(target)\n".utf8))
        exit(1)
    }
    close(fd)
    guard !r.isEmpty else { fail("no response from Bratty") }
    if r["gone"] as? Bool == true {
        FileHandle.standardError.write(Data("bratty: \(target) is gone\n".utf8))
        exit(2)
    }
    guard r["ok"] as? Bool == true else { fail(r["error"] as? String ?? "failed") }
    if json {
        var out = r
        out["ok"] = nil
        if let m = maxChars, let reply = r["reply"] as? String, reply.count > m {
            out["reply"] = String(reply.prefix(m))
            out["replyChars"] = reply.count  // (the full length, so the caller knows what was cut)
        }
        printJSON(out, pretty: pretty)
    } else if until == "finished" {
        print("finished" + ((r["exit"] as? Int).map { " exit \($0)" } ?? ""))
    } else {
        // Then the reply of a done turn, else what the row says (the question asked, the error).
        print(clean(r["state"]))
        let reply = r["state"] as? String == "done" ? r["reply"] as? String ?? "" : ""
        var more = reply.isEmpty ? r["detail"] as? String ?? "" : reply
        if let m = maxChars, more.count > m { more = String(more.prefix(m)) + " ...[cut, \(more.count) chars total]" }
        if !more.isEmpty { print(clean(more, keepNewlines: true)) }
    }
    exit(0)
}

// Titles, cwds and replies come from programs in the panes: no control characters reach this terminal.
// Fast check (a pane's cwd can be megabytes): strcspn for C0, DEL and 0xC2 (C1 is 0xC2 0x80-0x9F).
let rejectAll: [CChar] = ((1...0x1F).map { $0 } + [0x7F, 0xC2]).map { CChar(bitPattern: UInt8($0)) } + [0]
let rejectButNewline = rejectAll.filter { $0 != 0x0A }
func clean(_ v: Any?, keepNewlines: Bool = false) -> String {
    let s = v as? String ?? ""
    guard s.withCString({ strcspn($0, keepNewlines ? rejectButNewline : rejectAll) }) != s.utf8.count else { return s }
    return String(String.UnicodeScalarView(s.unicodeScalars.map {
        ($0.value < 0x20 && !(keepNewlines && $0.value == 0x0A)) || (0x7F...0x9F).contains($0.value) ? "?" : $0
    }))
}

let args = CommandLine.arguments.dropFirst()
guard let cmd = args.first else { usage() }
/// `reply --max-chars`, checked before asking.
var replyMax: Int?
var req: [String: Any]
switch cmd {
case "new-workspace":
    let (o, rest) = parse(args.dropFirst(), options: ["--cwd", "--cmd"])
    guard rest.allSatisfy({ $0 == "--background" }) else { usage() }
    req = ["cmd": "new-workspace"]
    if !rest.isEmpty { req["background"] = true }
    if let cwd = o["--cwd"] {
        req["cwd"] = URL(fileURLWithPath: cwd, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)).standardizedFileURL.path
    }
    if let c = o["--cmd"] { req["command"] = c }
case "new-tab":
    let (o, rest) = parse(args.dropFirst(), options: ["--pane", "--cmd"])
    guard rest.allSatisfy({ $0 == "--background" }) else { usage() }
    req = ["cmd": "new-tab", "background": !rest.isEmpty]
    if let p = o["--pane"] ?? env["BRATTY_PANE_ID"].flatMap({ $0.isEmpty ? nil : $0 }) { req["pane"] = p }
    if let c = o["--cmd"] { req["command"] = c }
case "split":
    failStatus = 3  // (an unknown pane or direction: 3, as for list --pane)
    let (o, rest) = parse(args.dropFirst(), options: ["--pane", "--dir", "--cmd"])
    guard rest.allSatisfy({ $0 == "--background" }) else { usage() }
    req = ["cmd": "split", "background": !rest.isEmpty, "dir": o["--dir"] ?? "right"]
    if let p = o["--pane"] ?? env["BRATTY_PANE_ID"].flatMap({ $0.isEmpty ? nil : $0 }) { req["pane"] = p }
    if let c = o["--cmd"] { req["command"] = c }
case "close", "focus", "rename":
    failStatus = 3
    let (_, flagged) = parse(args.dropFirst(), options: [])
    let rest = flagged.filter { !(cmd == "close" && $0 == "--force") }
    guard cmd == "rename" ? rest.count >= 2 : rest.count == 1 else { usage() }
    req = ["cmd": cmd, "pane": rest[0]]
    if cmd == "close", flagged.contains("--force") { req["force"] = true }
    if cmd == "rename" { req["title"] = rest.dropFirst().joined(separator: " ") }
case "send":
    let (o, flagged) = parse(args.dropFirst(), options: ["--pane"])
    let rest = flagged.filter { $0 != "--paste" && $0 != "--json" }
    guard !rest.isEmpty else { usage() }
    guard let pane = o["--pane"] ?? env["BRATTY_PANE_ID"] else { fail("send needs --pane ID (or run it inside a Bratty pane)") }
    req = ["cmd": "send", "pane": pane, "text": unescape(rest.joined(separator: " "))]
    if flagged.contains("--paste") { req["paste"] = true }
case "notify":
    let (o, rest) = parse(args.dropFirst(), options: ["--title"])
    guard !rest.isEmpty else { usage() }
    req = ["cmd": "notify", "text": rest.joined(separator: " ")]
    if let t = o["--title"] { req["title"] = t }
    if let p = env["BRATTY_PANE_ID"], !p.isEmpty { req["pane"] = p }
case "list":
    let (o, _) = parse(args.dropFirst(), options: ["--pane"])
    req = ["cmd": "list"]
    if let p = o["--pane"] { req["pane"] = p; failStatus = 3 }  // (an unknown pane: 3, as for wait)
case "read", "turns", "reply":
    failStatus = 3  // (an unknown pane: 3, as for wait)
    let (o, flagged) = parse(args.dropFirst(), options: ["--lines", "--turn", "--max-chars"])
    let rest = flagged.filter { !["--json", "--all", "--pretty"].contains($0) }
    guard rest.count == 1 else { fail("\(cmd) needs one pane id (bratty list shows them)") }
    req = ["cmd": cmd, "pane": rest[0]]
    func number(_ name: String, min: Int) -> Int? {
        guard let s = o[name] else { return nil }
        guard let v = Int(s), v >= min else { fail("\(name) needs a number, \(min) or more") }
        return v
    }
    if cmd == "read" { req["lines"] = number("--lines", min: 1) ?? 50 }
    if cmd == "turns", flagged.contains("--all") { req["all"] = true }
    if cmd == "reply", let t = number("--turn", min: 1) { req["turn"] = t }
    replyMax = number("--max-chars", min: 0)
case "history":
    failStatus = 3
    let (o, flagged) = parse(args.dropFirst(), options: ["--limit"])
    let rest = flagged.filter { $0 != "--json" && $0 != "--pretty" }
    guard rest.first == "search", rest.count > 1 else { usage() }
    req = ["cmd": "history", "query": rest.dropFirst().joined(separator: " ")]
    if let l = o["--limit"] {
        guard let v = Int(l), v >= 1 else { fail("--limit needs a number, 1 or more") }
        req["limit"] = v
    }
case "wait":
    wait(args.dropFirst())
case "-h", "--help", "help":
    print(usageText, terminator: "")
    exit(0)
case "--version":
    // The app's version: the Info.plist of the bundle this CLI sits in (Contents/Resources/bin/bratty).
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let plist = NSDictionary(contentsOf: exe.deletingLastPathComponent().appendingPathComponent("../../Info.plist").standardized)
    print("Bratty \(plist?["CFBundleShortVersionString"] as? String ?? "unknown")")
    exit(0)
default:
    usage()
}

if let t = paneToken() { req["token"] = t }
let r = request(req, timeout: cmd == "history" ? 60 : 5)  // (the first History search indexes every session)
guard r["ok"] as? Bool == true else { fail(r["error"] as? String ?? "failed") }
if cmd == "send", args.contains("--json") { printJSON(["ok": true, "state": r["state"] as? String ?? ""], pretty: false) }
if cmd == "list" {
    let wss = r["workspaces"] as? [[String: Any]] ?? []
    if args.contains("--json") {
        printJSON(wss, pretty: args.contains("--pretty"))
    } else {
        for ws in wss {
            print("\((ws["selected"] as? Bool) == true ? "*" : " ") workspace \(clean(ws["id"]))  \(clean(ws["title"]))")
            for p in ws["panes"] as? [[String: Any]] ?? [] {
                // A tab of a pane: "tab 2/3" (* the one shown).
                let tab = (p["tab"] as? Int).map { "tab \($0)/\(p["tabs"] as? Int ?? 0)\((p["tabShown"] as? Bool) == true ? "*" : "")  " } ?? ""
                let agent = clean(p["agent"])
                print("    pane \(clean(p["id"]))  \(tab)\(clean(p["title"]))  [\(clean(p["state"]))]  \(clean(p["cwd"]))"
                      + (agent.isEmpty ? "" : "  (\(agent))"))
            }
        }
    }
}
// Reading verbs: what comes back is text from other programs, so it goes through `clean` like list does.
let wantJSON = args.contains("--json"), wantPretty = args.contains("--pretty")
if cmd == "read" {
    let lines = r["lines"] as? [String] ?? []
    if wantJSON { printJSON(["lines": lines, "total": r["total"] as? Int ?? lines.count], pretty: wantPretty) }
    else { for l in lines { print(clean(l)) } }
}
if cmd == "turns" {
    let turns = r["turns"] as? [[String: Any]] ?? []
    if wantJSON { printJSON(turns, pretty: wantPretty) }
    else {
        for t in turns {
            print("\(t["index"] as? Int ?? 0)  \(clean(t["uuid"]))  \((t["hasReply"] as? Bool) == true ? "reply" : "-")  \(clean(t["prompt"]))")
        }
    }
}
if cmd == "reply" {
    var text = r["reply"] as? String ?? ""
    let total = text.count
    let cut = replyMax.flatMap { $0 < total ? $0 : nil }
    if let m = cut { text = String(text.prefix(m)) }
    if wantJSON {
        var out: [String: Any] = ["turn": r["turn"] as? Int ?? 0, "reply": text]
        if cut != nil { out["replyChars"] = total }  // (the full length, so the caller knows what was cut)
        printJSON(out, pretty: wantPretty)
    } else {
        print(clean(text, keepNewlines: true) + (cut != nil ? " ...[cut, \(total) chars total]" : ""))
    }
}
if cmd == "history" {
    let hits = r["hits"] as? [[String: Any]] ?? []
    if wantJSON { printJSON(hits, pretty: wantPretty) }
    else {
        for h in hits {
            print("\(clean(h["id"]))  \(clean(h["agent"]))  \(clean(h["updated"]))  \(clean(h["cwd"]))  \(clean(h["snippet"]))")
        }
    }
}
if cmd == "split" { print("pane \(r["pane"] as? String ?? "")") }
if cmd == "new-workspace" || cmd == "new-tab" {
    print("workspace \(r["workspace"] as? String ?? "") pane \(r["pane"] as? String ?? "")")
}
