import AppKit
import BrattyTerminal
@testable import BrattyUI

/// A stand-in `sftp`: applies batch commands to `$FAKE_ROOT` (the "remote" `/`) and prints like OpenSSH's.
/// Each launch and its arguments are logged, so a test can tell that nothing was started.
let fakeSFTP = #"""
#!/bin/sh
here=$(dirname "$0")
echo "$$" >> "$here/launches"
printf '%s\n' "$@" > "$here/args"
mode=$(cat "$here/mode" 2>/dev/null)
case $mode in
  auth) echo "me@host: Permission denied (publickey,password)." >&2; echo "Connection closed" >&2; exit 255 ;;
  hang) exec /bin/sleep 30 ;;
esac
export LC_ALL=C
root="$here/root"
cwd=/home/me
split() {
  printf '%s\n' "$1" | /usr/bin/awk '{ n=length($0); q=0; have=0; a=""
    for (i=1; i<=n; i++) { c=substr($0,i,1)
      if (c=="\\" && i<n) { i++; a=a substr($0,i,1); have=1 }
      else if (c=="\"") { q=!q; have=1 }
      else if (c==" " && !q) { if (have) print a; a=""; have=0 }
      else { a=a c; have=1 } }
    if (have) print a }'
}
die() { echo "$*" >&2; exit 1; }
set -f
while IFS= read -r line; do
  echo "sftp> $line"
  words=$(split "$line")
  IFS='
'
  set -- $words
  unset IFS
  case $1 in
    pwd) echo "Remote working directory: $cwd" ;;
    cd) [ -d "$root$2" ] || die "stat remote: No such file or directory"; cwd=$2 ;;
    ls) cd "$root$cwd" || die "Can't ls"
        /bin/ls -lan | /usr/bin/grep -v '^total' ;;
    get) if [ "$2" = -r ]; then
           [ -e "$root$3" ] || die "File \"$3\" not found."
           /bin/cp -RH "$root$3" "$4" || die "get failed"; continue
         fi
         [ -f "$root$2" ] || die "File \"$2\" not found."; /bin/cp "$root$2" "$3" || die "get failed" ;;
    put) case $mode in
           # A transfer that stops part way: some bytes are written, then it fails or hangs.
           putfail) printf part > "$root$3"; die "Connection reset" ;;
           puthang) printf part > "$root$3"; exec /bin/sleep 30 ;;
         esac
         /bin/cp "$2" "$root$3" 2>/dev/null || die "remote open \"$3\": No such file or directory"
         # Someone else creates a file while this one is in flight.
         if [ -f "$here/appear" ]; then printf theirs > "$root$(cat "$here/appear")"; fi ;;
    mkdir) /bin/mkdir "$root$2" 2>/dev/null || die "remote mkdir \"$2\": Failure" ;;
    # Like sftp: plain rename replaces the target (posix-rename), -l refuses one that exists.
    rename) if [ "$2" = -l ]; then shift; [ -e "$root$3" ] && die "remote rename \"$2\" to \"$3\": Failure"; fi
            [ -d "$root$3" ] && [ ! -d "$root$2" ] && die "remote rename \"$2\" to \"$3\": Failure"
            /bin/mv -f "$root$2" "$root$3" 2>/dev/null || die "remote rename \"$2\" to \"$3\": Failure" ;;
    chmod) /bin/chmod "$2" "$root$3" 2>/dev/null || die "remote setstat \"$3\": Failure" ;;
    rm) /bin/rm "$root$2" 2>/dev/null || die "remote delete \"$2\": Failure" ;;
    rmdir) /bin/rmdir "$root$2" 2>/dev/null || die "remote rmdir \"$2\": Failure" ;;
    *) die "Invalid command." ;;
  esac
done
"""#

/// `--ssh-files`: the argv parser, the listing parser, `SFTPFileSystem` against the fake tool, and what a pane's
/// shell is given. No ssh or sftp of this run reaches a host.
@MainActor
func runSSHFiles() async -> Int32 {
    let r = Report()
    let c = makeController()
    let fm = FileManager.default
    let dir = URL(fileURLWithPath: "/tmp/bratty-sshfiles-\(getpid())", isDirectory: true)
    defer { try? fm.removeItem(at: dir) }
    let root = dir.appendingPathComponent("root")
    let home = root.appendingPathComponent("home/me")
    let local = dir.appendingPathComponent("local")
    for d in [home, local] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
    func script(_ name: String, _ text: String) -> String {
        let url = dir.appendingPathComponent(name)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        chmod(url.path, 0o755)
        return url.path
    }
    func read(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    func launches() -> [String] { read(dir.appendingPathComponent("launches")).split(separator: "\n").map(String.init) }
    func mode(_ m: String) { try? m.write(to: dir.appendingPathComponent("mode"), atomically: true, encoding: .utf8) }
    r.section = "ssh-files"
    func check(_ name: String, _ ok: Bool, _ detail: String = "") { r.check("[ssh-files] " + name, ok, detail) }

    // MARK: argv

    func parse(_ argv: [String], _ destination: String?, _ options: [String] = []) {
        let d = SSHSession.destination(forArguments: argv)
        check("argv \(argv.joined(separator: " "))", d?.destination == destination && (d?.options ?? []) == options, "\(d as Any)")
    }
    parse(["ssh", "host"], "host")
    parse(["ssh", "-p", "2222", "user@host"], "user@host", ["-p", "2222"])
    parse(["/usr/bin/ssh", "-o", "Port=22", "-J", "jump", "host", "uname", "-a"], "host", ["-o", "Port=22", "-J", "jump"])
    parse(["ssh", "-l", "me", "-i", "key", "host"], "host", ["-l", "me", "-i", "key"])
    parse(["ssh", "-L", "8080:other:80", "-o", "ProxyCommand=nc evil 22", "-vvp2200", "-b", "host2", "host", "-t", "vim", "-p", "1"],
          "host", ["-o", "ProxyCommand=nc evil 22", "-p", "2200"])
    parse(["ssh", "-o", "ControlMaster=auto", "-o", "ControlPath=/x/%C", "-o", "ControlPersist=no", "-A", "host"], "host")
    parse(["ssh", "ssh://me@host:2022"], "me@host", ["-p", "2022"])
    parse(["ssh", "-O", "exit", "host"], nil)
    parse(["ssh", "--", "-oProxyCommand=x"], nil)
    parse(["mosh", "host"], nil)
    let named = SSHSession.destination(forArguments: ["ssh", "-l", "me", "-p", "7", "fe80::1"])
    check("display name, sftp's option spelling and IPv6 brackets", named?.displayName == "me@fe80::1"
          && named?.sftpOptions == ["-o", "User=me", "-o", "Port=7"] && named?.sftpDestination == "[fe80::1]", "\(named as Any)")

    // MARK: listing

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 1))!
    let entries = SFTPFileSystem.parseListing("""
    sftp> ls -lan
    drwxr-xr-x    3 501      20             96 Jan  5 10:00 .
    drwxr-xr-x    3 501      20             96 Jan  5 10:00 ..
    -rw-r--r--    1 501      20             12 Dec 31 23:59 b file  two spaces
    lrwxr-xr-x    1 501      20              4 Jan  5 10:00 Alink -> /etc
    drwx------    2 501      20             64 Mar  7  2019 zdir
    -rw-r--r--    ? 0        0      5000000000 Feb  2  2020 C.bin
    """, now: now)
    check("directories first, then names ignoring case; . and .. dropped",
          entries.map(\.name) == ["zdir", "Alink", "b file  two spaces", "C.bin"], "\(entries.map(\.name))")
    let parts = entries.map { $0.modified.map { calendar.dateComponents([.year, .month, .day, .hour], from: $0) } }
    check("Mon DD HH:MM is this year, or last year when that would be the future",
          parts.count == 4 && parts[2]?.year == 2025 && parts[2]?.hour == 23 && parts[1]?.year == 2026)
    check("Mon DD  YYYY, a symlink, a directory, a large size", parts.count == 4 && parts[0]?.year == 2019
          && entries[0].isDirectory && entries[1].isSymlink && !entries[1].isDirectory
          && entries[3].size == 5_000_000_000 && entries[0].permissions == "drwx------", "\(entries)")

    // MARK: SFTPFileSystem

    let sftp = script("sftp", fakeSFTP)
    let control = c.paths.sshControlDirectory() ?? ""
    let fs = SFTPFileSystem(destination: SSHDestination(destination: "me@host", options: ["-p", "2222"]),
                            controlDirectory: control, environment: ["BRATTY_SFTP_BIN": sftp])
    func error(_ body: () async throws -> Void) async -> RemoteFSError? {
        do { try await body(); return nil } catch { return error as? RemoteFSError }
    }
    let login = try? await fs.home()
    check("home() is the login directory", login == "/home/me", "\(login as Any)")
    let args = read(dir.appendingPathComponent("args")).split(separator: "\n").map(String.init)
    check("sftp runs in batch mode on the shared connection", args == ["-b", "-", "-o", "ControlMaster=no", "-o",
          "ControlPath=\(control)/%C", "-o", "BatchMode=yes", "-o", "LogLevel=ERROR", "-o", "Port=2222", "me@host"], "\(args)")

    let odd = #"a b "q" \back 'x' $HOME *.txt"#
    let source = local.appendingPathComponent(odd)
    let bytes = Data((0..<70000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    try? bytes.write(to: source)
    var failure = await error { try await fs.upload(source, to: "/home/me") }
    check("a path with spaces, quotes and backslashes reaches the tool intact",
          failure == nil && fm.contents(atPath: home.appendingPathComponent(odd).path) == bytes,
          "\(failure as Any) \((try? fm.contentsOfDirectory(atPath: home.path)) ?? [])")
    var listed = (try? await fs.list("/home/me")) ?? []
    check("upload then list shows the file", listed.map(\.name) == [odd] && listed.first?.size == Int64(bytes.count), "\(listed)")
    let back = local.appendingPathComponent("back")
    try? Data("old".utf8).write(to: back)
    failure = await error { try await fs.download("/home/me/" + odd, to: back) }
    check("download brings back identical bytes", failure == nil && fm.contents(atPath: back.path) == bytes, "\(failure as Any)")
    failure = await error { try await fs.download("/home/me/nope", to: local.appendingPathComponent("nope")) }
    let parts2 = ((try? fm.contentsOfDirectory(atPath: local.path)) ?? []).filter { $0.hasPrefix(".bratty-part") || $0 == "nope" }
    check("a failing tool gives failed with its first line; no partial file",
          failure == .failed(#"File "/home/me/nope" not found."#) && parts2.isEmpty, "\(failure as Any) \(parts2)")

    let before = launches().count
    var refused: [RemoteFSError?] = []
    refused.append(await error { try await fs.makeDirectory("/home/me/a\nrm x") })
    refused.append(await error { try await fs.rename("/home/me/" + odd, to: "/home/me/..") })
    refused.append(await error { _ = try await fs.list("/home/me\r") })
    let bad = RemoteEntry(name: "x\nrm y", isDirectory: false, isSymlink: false, size: 0, modified: nil, permissions: "-")
    refused.append(await error { try await fs.remove(bad, in: "/home/me") })
    check("a newline in a name is invalidName and starts no process",
          refused.allSatisfy { if case .invalidName = $0 { true } else { false } } && launches().count == before,
          "\(refused) \(launches().count - before) launches")

    failure = await error {
        try await fs.makeDirectory("/home/me/sub")
        try await fs.rename("/home/me/" + odd, to: "/home/me/sub/renamed")
    }
    listed = (try? await fs.list("/home/me/sub")) ?? []
    check("mkdir and rename", failure == nil && listed.map(\.name) == ["renamed"], "\(failure as Any) \(listed)")
    let sub = (try? await fs.list("/home/me"))?.first { $0.name == "sub" }
    if let sub, let file = listed.first {
        failure = await error { try await fs.remove(sub, in: "/home/me") }
        check("remove of a non-empty directory fails", failure == .failed(#"remote rmdir "/home/me/sub": Failure"#)
              && fm.fileExists(atPath: home.appendingPathComponent("sub/renamed").path), "\(failure as Any)")
        failure = await error {
            try await fs.remove(file, in: "/home/me/sub")
            try await fs.remove(sub, in: "/home/me")
        }
        check("remove a file, then the empty directory", failure == nil && !fm.fileExists(atPath: home.appendingPathComponent("sub").path),
              "\(failure as Any)")
    } else {
        check("remove: the directory and file are listed", false, "\(listed)")
    }

    let tree = home.appendingPathComponent("tree"), outside = home.appendingPathComponent("outside")
    try? fm.createDirectory(at: tree.appendingPathComponent("a b/empty"), withIntermediateDirectories: true)
    try? fm.createDirectory(at: outside, withIntermediateDirectories: true)
    for path in ["tree/one", "tree/two", "tree/a b/.hidden", "outside/keep"] {
        try? path.write(to: home.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
    try? fm.createSymbolicLink(at: tree.appendingPathComponent("link"), withDestinationURL: outside)
    let copy = local.appendingPathComponent("copy")
    failure = await error { try await fs.downloadFolder("/home/me/tree", to: copy) }
    check("a folder downloads with its subfolders and hidden files", failure == nil
          && read(copy.appendingPathComponent("a b/.hidden")) == "tree/a b/.hidden" && read(copy.appendingPathComponent("one")) == "tree/one"
          && fm.fileExists(atPath: copy.appendingPathComponent("a b/empty").path), "\(failure as Any)")
    if let entry = (try? await fs.list("/home/me"))?.first(where: { $0.name == "tree" }) {
        failure = await error { for step in try await fs.removalSteps(entry, in: "/home/me") { try await fs.remove(step) } }
    }
    check("a folder is removed with everything in it; what a link points to stays", failure == nil
          && !fm.fileExists(atPath: tree.path) && read(outside.appendingPathComponent("keep")) == "outside/keep", "\(failure as Any)")

    // The same against OpenSSH's own sftp and sftp-server, on a temp folder: no ssh, no host.
    let real = SFTPFileSystem(destination: SSHDestination(destination: "me@host", options: []), controlDirectory: nil,
                              environment: ["BRATTY_SFTP_BIN": script("real-sftp", "#!/bin/sh\nexec /usr/bin/sftp -b - -D /usr/libexec/sftp-server\n")])
    try? fm.createDirectory(at: tree.appendingPathComponent("a b/empty"), withIntermediateDirectories: true)
    for name in ["*.txt", "q\"x", "a b/.hidden"] {
        try? name.write(to: tree.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    try? fm.createSymbolicLink(at: tree.appendingPathComponent("link"), withDestinationURL: outside)
    let realCopy = local.appendingPathComponent("real-copy"), linkCopy = local.appendingPathComponent("link-copy")
    failure = await error {
        try await real.downloadFolder(tree.path, to: realCopy)
        try await real.downloadFolder(tree.path + "/link", to: linkCopy)
    }
    check("real sftp: a folder, and a link to one, download", failure == nil && read(realCopy.appendingPathComponent("a b/.hidden")) == "a b/.hidden"
          && read(realCopy.appendingPathComponent("*.txt")) == "*.txt" && read(linkCopy.appendingPathComponent("keep")) == "outside/keep",
          "\(failure as Any)")
    failure = .failed("tree is not listed")
    if let entry = (try? await real.list(home.path))?.first(where: { $0.name == "tree" }) {
        failure = await error { for step in try await real.removalSteps(entry, in: home.path) { try await real.remove(step) } }
    }
    check("real sftp: a folder is removed with everything in it; what a link points to stays", failure == nil
          && !fm.fileExists(atPath: tree.path) && read(outside.appendingPathComponent("keep")) == "outside/keep", "\(failure as Any)")
    try? fm.removeItem(at: outside)

    // MARK: nothing destroys an existing file

    let safe = home.appendingPathComponent("safe")
    try? fm.createDirectory(at: safe, withIntermediateDirectories: true)
    func remote(_ name: String) -> String { read(safe.appendingPathComponent(name)) }
    func seed(_ name: String, _ text: String) { try? text.write(to: safe.appendingPathComponent(name), atomically: true, encoding: .utf8) }
    func files() -> [String] { ((try? fm.contentsOfDirectory(atPath: safe.path)) ?? []).sorted() }
    func localFile(_ name: String, _ text: String) -> URL {
        let url = local.appendingPathComponent(name)
        try? text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
    seed("draft.txt", "draft"); seed("report.txt", "report")
    failure = await error { try await fs.move("/home/me/safe/draft.txt", to: "/home/me/safe/report.txt") }
    check("renaming onto an existing name leaves both files with their bytes",
          failure != nil && remote("draft.txt") == "draft" && remote("report.txt") == "report", "\(failure as Any) \(files())")
    failure = await error { try await fs.move("/home/me/safe/draft.txt", to: "/home/me/safe/REPORT.txt") }
    check("…also when only the case differs", failure != nil && remote("draft.txt") == "draft" && remote("report.txt") == "report",
          "\(failure as Any) \(files())")
    failure = await error { try await fs.renameNew("/home/me/safe/draft.txt", to: "/home/me/safe/report.txt") }
    check("a rename that lost the race is refused by the server", failure != nil && remote("report.txt") == "report"
          && read(dir.appendingPathComponent("args")).contains("BatchMode"), "\(failure as Any)")
    failure = await error { try await fs.move("/home/me/safe/draft.txt", to: "/home/me/safe/Draft.txt") }
    check("a case-only rename of the file itself works", failure == nil && files() == ["Draft.txt", "report.txt"], "\(failure as Any) \(files())")

    let new = localFile("report.txt", "new bytes")
    seed("report.txt", "report")
    let untouched = ["Draft.txt", "report.txt"]
    mode("putfail")
    failure = await error { try await fs.store(new, in: "/home/me/safe", as: "report.txt", replacing: true) }
    check("a failing upload leaves the original byte-identical and no temp file",
          failure == .failed("Connection reset") && remote("report.txt") == "report" && files() == untouched,
          "\(failure as Any) \(remote("report.txt")) \(files())")
    mode("puthang")
    seed("report.txt", "report")
    let started = launches().count
    let upload = Task { await error { try await fs.store(new, in: "/home/me/safe", as: "report.txt", replacing: true) } }
    for _ in 0..<200 where launches().count == started || files() == untouched && remote("report.txt") == "report" { await sleepMs(20) }
    upload.cancel()
    failure = await upload.value
    check("a cancelled upload leaves the original byte-identical and no temp file",
          failure == .cancelled && remote("report.txt") == "report" && files() == untouched,
          "\(failure as Any) \(remote("report.txt")) \(files())")
    mode("")
    seed("report.txt", "report")
    chmod(safe.appendingPathComponent("report.txt").path, 0o600)
    failure = await error { try await fs.store(new, in: "/home/me/safe", as: "report.txt", replacing: true) }
    var info = stat()
    check("Replace has the new bytes, keeps the old mode, leaves no temp file",
          failure == nil && remote("report.txt") == "new bytes" && files() == untouched
          && lstat(safe.appendingPathComponent("report.txt").path, &info) == 0 && info.st_mode & 0o777 == 0o600,
          "\(failure as Any) \(files()) \(String(info.st_mode, radix: 8))")
    try? "/home/me/safe/late.txt".write(to: dir.appendingPathComponent("appear"), atomically: true, encoding: .utf8)
    failure = await error { try await fs.upload(localFile("late.txt", "mine"), to: "/home/me/safe") }
    check("a new file whose name appears mid-transfer is not overwritten",
          failure != nil && remote("late.txt") == "theirs" && files() == ["Draft.txt", "late.txt", "report.txt"],
          "\(failure as Any) \(remote("late.txt")) \(files())")
    try? fm.removeItem(at: dir.appendingPathComponent("appear"))
    let launched = launches().count
    failure = await error { try await fs.makeDirectory("/home/me/" + String(repeating: "x", count: 2100)) }
    check("a batch line sftp would split is refused", failure == .failed("The path is too long for sftp.")
          && launches().count == launched, "\(failure as Any)")
    check("an ssh run by git, scp or rsync is not a session",
          [["ssh", "host", "git-upload-pack 'a/b'"], ["ssh", "-o", "SendEnv=GIT_PROTOCOL", "host", "git-receive-pack", "r"],
           ["ssh", "-x", "--", "host", "scp", "-t", "."], ["ssh", "host", "rsync", "--server", "."], ["ssh", "-s", "host", "sftp"]]
              .allSatisfy { SSHSession.destination(forArguments: $0) == nil })

    mode("auth")
    failure = await error { _ = try await fs.home() }
    if case .notConnected(let text) = failure {
        check("a BatchMode login failure is notConnected, and says what to do",
              text.contains("new Bratty pane") && text.contains("Permission denied"), text)
    } else {
        check("a BatchMode login failure is notConnected", false, "\(failure as Any)")
    }
    mode("hang")
    let count = launches().count
    let transfer = Task { await error { try await fs.download("/home/me/big", to: local.appendingPathComponent("big")) } }
    for _ in 0..<200 where launches().count == count { await sleepMs(20) }
    let pid = pid_t(launches().last ?? "") ?? 0
    let start = Date()
    transfer.cancel()
    failure = await transfer.value
    await sleepMs(100)
    check("cancel mid-transfer throws cancelled and leaves no process", failure == .cancelled && launches().count == count + 1
          && pid > 0 && kill(pid, 0) != 0 && Date().timeIntervalSince(start) < 5, "\(failure as Any) pid \(pid)")
    mode("")

    let ssh = script("ssh", "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$(dirname \"$0\")/ssh-args\"\n")
    let shared = await SSHSession.isShared(SSHDestination(destination: "host"), controlDirectory: control,
                                           environment: ["BRATTY_SSH_BIN": ssh])
    let checkArgs = read(dir.appendingPathComponent("ssh-args"))
    check("isShared runs ssh -O check on the control path", shared && checkArgs.hasPrefix("-O\ncheck\n-o\nControlPath=\(control)/%C\n"), checkArgs)

    // MARK: the pane

    var st = stat()
    check("the control dir is 0700, and a socket in it fits in 104 bytes", lstat(control, &st) == 0 && st.st_mode & 0o777 == 0o700
          && control.utf8.count + 58 < 104, "\(control) \(String(st.st_mode, radix: 8))")
    let short = URL(fileURLWithPath: "/tmp/bratty-s\(getpid())")
    defer { try? fm.removeItem(at: short) }
    let own = BrattyPaths(environment: ["BRATTY_STATE_DIR": short.path]).sshControlDirectory()
    check("a short state dir holds its own ssh dir", own == short.path + "/ssh", "\(own as Any)")

    func paneEnv() async -> [String: String] {
        let pane = c.newWorkspace().panes[0]
        _ = await sinks.waitReady(pane.id)
        var env: [String: String] = [:]
        for line in read(sinks.dir.appendingPathComponent("\(pane.id).env")).split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            env[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        return env
    }
    var env = await paneEnv()
    check("a pane has BRATTY_SSH_CONTROL_DIR and the wrapper's ZDOTDIR", env["BRATTY_SSH_CONTROL_DIR"] == control
          && env["ZDOTDIR"] == control + "/bratty-shell/zsh", "\(env["BRATTY_SSH_CONTROL_DIR"] as Any) \(env["ZDOTDIR"] as Any)")
    c.settings.sshConnectionSharing = false
    env = await paneEnv()
    check("setting off: a new pane gets no control dir and no wrapper", env["PATH"] != nil && env["BRATTY_SSH_CONTROL_DIR"] == nil
          && env["ZDOTDIR"]?.hasSuffix("/bratty-shell/zsh") != true && !env.keys.contains { $0.hasPrefix("BASH_FUNC_ssh") }, "\(env.keys.sorted())")
    c.settings.sshConnectionSharing = true
    let off = SSHSession.paneEnvironment(["A": "1"], paths: c.paths, enabled: false)
    check("setting off adds nothing to the environment", off == ["A": "1"], "\(off)")

    // The function in real shells: the fake ssh above (first on PATH) records what it was given.
    let userHome = dir.appendingPathComponent("userhome")
    try? fm.createDirectory(at: userHome, withIntermediateDirectories: true)
    try? "export FROM_USER_ZSHENV=yes\n".write(to: userHome.appendingPathComponent(".zshenv"), atomically: true, encoding: .utf8)
    var shellEnv = SSHSession.paneEnvironment([:], paths: c.paths, enabled: true, inherited: ["SHELL": "/bin/zsh"])
    shellEnv["HOME"] = userHome.path
    shellEnv["PATH"] = dir.path + ":/usr/bin:/bin"
    let options = ["-o", "ControlMaster=auto", "-o", "ControlPath=\(control)/%C", "-o", "ControlPersist=no"]
    func run(_ shell: String, _ command: String, tty: Bool) -> [String] {
        let argsURL = dir.appendingPathComponent("ssh-args")
        try? fm.removeItem(at: argsURL)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-i", "-c", command]
        p.environment = shellEnv
        p.currentDirectoryURL = userHome
        var master: Int32 = -1, slave: Int32 = -1
        if tty, openpty(&master, &slave, nil, nil, nil) == 0 {
            let handle = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
            p.standardInput = handle
            p.standardOutput = handle
        } else {
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
        }
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit() } catch { return ["\(error)"] }
        if master >= 0 { close(master); close(slave) }
        return read(argsURL).split(separator: "\n").map(String.init)
    }
    for shell in ["/bin/zsh", "/bin/bash"] {
        let name = (shell as NSString).lastPathComponent
        var got = run(shell, "ssh -p 2 'a b'", tty: false)
        check("\(name): without a terminal ssh is passed through untouched", got == ["-p", "2", "a b"], "\(got)")
        got = run(shell, "ssh host uname", tty: true)
        check("\(name): on a terminal ssh shares its connection", got == options + ["host", "uname"], "\(got)")
        got = run(shell, "ssh -O exit host", tty: true)
        check("\(name): an -O control command is untouched", got == ["-O", "exit", "host"], "\(got)")
    }
    let user = run("/bin/zsh", "ssh \"$FROM_USER_ZSHENV\" \"${ZDOTDIR-unset}\"", tty: false)
    check("zsh still reads the user's .zshenv and gets their ZDOTDIR back", user == ["yes", "unset"], "\(user)")
    let fish = read(URL(fileURLWithPath: control + "/bratty-shell/fish/vendor_conf.d/bratty-ssh.fish"))
    check("fish gets the function through XDG_DATA_DIRS", fish.contains("function ssh")
          && shellEnv["XDG_DATA_DIRS"]?.hasPrefix(control + "/bratty-shell:") == true, shellEnv["XDG_DATA_DIRS"] ?? "-")
    return finish(r, c)
}
