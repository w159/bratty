import BrattyProjects
import Darwin
import Foundation
import Testing
@testable import BrattyWorkspace

private func temp() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-ws-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return URL(fileURLWithPath: url.path).resolvingSymlinksInPath()
}

private func put(_ text: String, _ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

private func git(_ repo: URL, _ args: String...) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", repo.path, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false",
                   "-c", "core.hooksPath=/dev/null"] + args
    p.environment = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
}

private let client = GitClient(environment: ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null",
                                             "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t",
                                             "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t",
                                             "GIT_COMMITTER_EMAIL": "t@t"])

@Test func localFilesListRenameAndNeverFollowALinkOut() async throws {
    let base = try temp()
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("root"), outside = base.appendingPathComponent("outside")
    let bin = base.appendingPathComponent("bin")
    try put("keep", outside.appendingPathComponent("keep.txt"))
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let fs = LocalFS(root: root) { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) }

    let hostile = ["-rf", "a b", "new\nline", "$(touch x)", "'q\"", "..."]
    for name in hostile { try put("x", root.appendingPathComponent(name)) }
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("out"), withDestinationURL: outside)
    let listed = try await fs.list(root.path)
    #expect(Set(listed.map(\.name)) == Set(hostile + ["out"]))
    let link = try #require(listed.first { $0.name == "out" })
    #expect(link.isSymlink && !link.isDirectory)

    // Through the link: refused. The link itself: only the link goes.
    let inner = try await fs.list(root.path + "/out")[0]
    await #expect(throws: RemoteFSError.self) { try await fs.remove(inner, in: root.path + "/out") }
    await #expect(throws: RemoteFSError.self) { try await fs.trash(inner, in: root.path + "/out") }
    try await fs.trash(link, in: root.path)
    #expect(text(outside.appendingPathComponent("keep.txt")) == "keep")

    try await fs.makeDirectory(root.path + "/dir")
    await #expect(throws: RemoteFSError.self) { try await fs.renameNew(root.path + "/a b", to: root.path + "/...") }
    try await fs.renameNew(root.path + "/a b", to: root.path + "/dir/b")
    let dir = try #require(try await fs.list(root.path).first { $0.name == "dir" })
    await #expect(throws: RemoteFSError.self) { try await fs.remove(dir, in: root.path) }
    await #expect(throws: RemoteFSError.self) { try await fs.copyIn(root.appendingPathComponent("dir"), to: root.path + "/dir") }
    try await fs.copyIn(outside, to: root.path)
    #expect(text(root.appendingPathComponent("outside/keep.txt")) == "keep")
    await #expect(throws: RemoteFSError.self) { try await fs.copyIn(outside, to: root.path) }
}

@Test func twentyThousandEntriesListQuickly() async throws {
    let root = try temp()
    defer { try? FileManager.default.removeItem(at: root) }
    for i in 0..<20_000 { close(open(root.path + "/f\(i)", O_CREAT | O_WRONLY, 0o644)) }
    let clock = ContinuousClock(), start = clock.now
    let count = try await LocalFS(root: root).list(root.path).count
    let took = clock.now - start
    #expect(count == 20_000)
    #expect(took < .milliseconds(500), "\(took)")
}

@Test func processTreeFindsChildrenArgumentsAndPorts() throws {
    let server = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(server) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(server, $0, length) == 0 && listen(server, 1) == 0 && getsockname(server, $0, &length) == 0
        }
    }
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["30"]
    try child.run()
    defer { child.terminate() }
    let first = ProcessTree.snapshot(of: getppid())
    let me = try #require(first.processes.first { $0.pid == getpid() })
    #expect(me.depth == 1 && me.memory > 0 && me.ports.contains(Int(UInt16(bigEndian: address.sin_port))))
    let sleeper = try #require(first.processes.first { $0.pid == child.processIdentifier })
    #expect(sleeper.parent == getpid() && sleeper.depth == 2 && sleeper.arguments == ["/bin/sleep", "30"])
    let again = ProcessTree.snapshot(of: getppid(), previous: first)
    #expect(again.processes.allSatisfy { $0.cpu >= 0 })
}

@Test func tmuxSocketAndGrouping() {
    #expect(ProcessTree.tmuxSocket(arguments: ["tmux", "-u", "-S", "/tmp/s", "attach"], environment: []) == "/tmp/s")
    #expect(ProcessTree.tmuxSocket(arguments: ["tmux", "-Lwork"], environment: [], user: 7) == "/private/tmp/tmux-7/work")
    #expect(ProcessTree.tmuxSocket(arguments: ["tmux", "new", "-S", "x"], environment: ["TMUX_TMPDIR=/t"], user: 7)
            == "/t/tmux-7/default")
    let sep = TmuxStatus.makeSeparator()
    let rows = [["1", "$1", "@2", "%3"], ["1", "$1", "@1", "%1"], ["1", "$0", "@0", "%0"]].map {
        ($0 + ["0", "", "0", "1", "1", "1", "zsh", "s", "w", "t"]).map { sep + $0 }.joined()
    }
    let sessions = ProcessTree.sessions(TmuxStatus.parse(rows.joined(separator: "\n"), separator: sep))
    #expect(sessions.map(\.id) == ["$0", "$1"])
    #expect(sessions[1].windows.map(\.id) == ["@1", "@2"])
}

@Test func changesStageDiscardAndCommit() async throws {
    let base = try temp()
    defer { try? FileManager.default.removeItem(at: base) }
    let repo = base.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try git(repo, "init", "-q", "-b", "main")
    let reader = ChangesReader(git: client, backups: base.appendingPathComponent("backups"))
    func file(_ name: String, _ scope: ChangeScope = .workingTree) async throws -> ChangedFile {
        try #require(try await reader.read(repo.path, scope: scope).files.first { $0.path == name })
    }
    func url(_ name: String) -> URL { repo.appendingPathComponent(name) }

    // No commits yet.
    try put("one\ntwo\n", url("a.txt"))
    #expect(try await file("a.txt").added == 2)
    try put("old name\nsame\nlines\n", url("move me"))
    try git(repo, "add", "-A")
    try git(repo, "commit", "-qm", "first")
    try git(repo, "branch", "base")
    try git(repo, "branch", "-u", "base")

    try put("one\nTWO\nthree\n", url("a.txt"))
    try git(repo, "mv", "move me", "moved \u{e9}")
    try Data([0, 1, 2, 0]).write(to: url("bin"))
    try put("new\n", url("*"))
    let set = try await reader.read(repo.path, scope: .workingTree)
    #expect(set.branch == "main" && set.upstream == "base")
    #expect(set.files.map(\.path) == ["*", "a.txt", "bin", "moved \u{e9}"])
    #expect(set.files[1].added == 2 && set.files[1].removed == 1 && set.files[1].unstaged)
    #expect(set.files[2].isBinary && set.files[2].added == nil)
    #expect(set.files[3].kind == .renamed && set.files[3].oldPath == "move me")
    let diff = try await reader.diff(repo.path, file: set.files[1], scope: .workingTree)
    #expect(diff.hunks.first?.lines.map(\.kind) == [.context, .removed, .added, .added])
    #expect(diff.hunks.first?.lines.last?.new == 3)
    #expect(try await reader.diff(repo.path, file: set.files[2], scope: .workingTree).isBinary)
    #expect(try await reader.diff(repo.path, file: set.files[0], scope: .workingTree).hunks.first?.lines.count == 1)

    // The hostile name "*" stages only itself.
    try await reader.stage(repo.path, file: set.files[0])
    #expect(try await file("a.txt").staged == false)
    try await reader.unstage(repo.path, file: try await file("*"))
    #expect(try await file("*").kind == .untracked)

    let backup = try await reader.discard(repo.path, file: try await file("a.txt"))
    #expect(text(url("a.txt")) == "one\ntwo\n")
    #expect(text(backup.appendingPathComponent("a.txt")) == "one\nTWO\nthree\n")
    try await reader.discard(repo.path, file: try await file("*"))
    #expect(!FileManager.default.fileExists(atPath: url("*").path))
    try await reader.discard(repo.path, file: try await file("moved \u{e9}"))
    #expect(text(url("move me")) != nil && text(url("moved \u{e9}")) == nil)

    try put("big\n" + String(repeating: "line of text\n", count: 60_000), url("a.txt"))
    #expect(try await reader.diff(repo.path, file: try await file("a.txt"), scope: .workingTree).truncated)
    try await reader.stage(repo.path, file: try await file("a.txt"))
    try await reader.commit(repo.path, message: "second")
    let ahead = try await reader.read(repo.path, scope: .upstream)
    #expect(ahead.ahead == 1 && ahead.commits.map(\.subject) == ["second"])
    #expect(ahead.files.map(\.path) == ["a.txt", "bin"])
    let one = try await reader.read(repo.path, scope: .commit(ahead.commits[0].hash))
    #expect(one.files.map(\.path) == ["a.txt"])
    await #expect(throws: GitError.self) { try await reader.read(repo.path, scope: .commit("--output=x")) }

    // Conflict.
    try git(repo, "checkout", "-q", "base")
    try put("other\n", url("a.txt"))
    try git(repo, "commit", "-qam", "other")
    try git(repo, "merge", "-q", "main")
    let conflicted = try await file("a.txt")
    #expect(conflicted.kind == .conflicted)
    #expect(try await reader.diff(repo.path, file: conflicted, scope: .workingTree).conflicted)
    try await reader.discard(repo.path, file: conflicted)
    #expect(text(url("a.txt")) == "other\n")
}

@Test func boardReadsTicksEditsAndAdds() throws {
    let folder = try temp()
    defer { try? FileManager.default.removeItem(at: folder) }
    let todo = folder.appendingPathComponent("TODO.md")
    try put("# T\r\n- [ ] first\r\n- [x] done\r\n```\r\n- [ ] in code\r\n```\r\n  * [ ] second", todo)
    try put("- [ ] later\n", folder.appendingPathComponent("docs/ROADMAP.md"))
    let store = ProjectStore(file: folder.appendingPathComponent("state.json"))
    let board = ProjectBoard(folder: folder, store: store)
    try board.add("mine", to: .tasks)
    var items = try board.load(agent: [AgentTodo(title: "agent", state: .doing, session: "s", index: 0)])
    #expect(items.map(\.title) == ["mine", "agent", "first", "second", "later"])
    #expect(items[2].source == .file(path: "TODO.md", line: 2))
    #expect(throws: BoardError.readOnly) { try board.tick(items[1]) }
    try board.tick(items[0])
    try board.tick(items[2])
    #expect(text(todo) == "# T\r\n- [x] first\r\n- [x] done\r\n```\r\n- [ ] in code\r\n```\r\n  * [ ] second")
    // The old item was read before that write.
    #expect(throws: BoardError.changed) { try board.edit(items[3], title: "x") }
    items = try board.load()
    try board.edit(items[0], title: "2nd [ ] $1")
    try board.add("third", to: .file("TODO.md"))
    #expect(text(todo)?.hasSuffix("  * [ ] 2nd [ ] $1\r\n- [ ] third\r\n") == true)
    #expect(throws: BoardError.self) { try board.add("two\nlines", to: .tasks) }
    #expect(throws: BoardError.self) { try board.add("x", to: .file("../x.md")) }

    // A linked plan file is neither read nor written.
    let secret = folder.appendingPathComponent("secret.md")
    try put("- [ ] secret\n", secret)
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("ROADMAP.md"), withDestinationURL: secret)
    #expect(try !board.load().contains { $0.title == "secret" })
    #expect(throws: BoardError.self) { try board.add("x", to: .file("ROADMAP.md")) }
}

/// A private server on its own socket: the user's tmux is never touched.
@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/tmux")))
func tmuxViewReadsAPrivateServer() async throws {
    let socket = "/tmp/bratty-ws-\(UUID().uuidString.prefix(8))"
    func tmux(_ args: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/tmux")
        p.arguments = ["-f", "/dev/null", "-S", socket] + args
        try p.run()
        p.waitUntilExit()
    }
    try tmux("new-session", "-d", "-s", "work", "-n", "one", "sleep 30")
    defer { try? tmux("kill-server"); unlink(socket) }
    try tmux("new-window", "-d", "-t", "work", "-n", "two", "sleep 30")
    let client = ProcessInfoRow(pid: -1, parent: 1, depth: 1, name: "tmux", arguments: ["tmux", "-S", socket], cpu: 0,
                                cpuTime: 0, memory: 0, started: Date(), ports: [])
    let view = try #require(await ProcessTree.tmux(for: client, tmux: "/opt/homebrew/bin/tmux"))
    #expect(view.sessions.map(\.name) == ["work"] && view.sessions[0].windows.map(\.name) == ["one", "two"])
    #expect(view.currentSession == nil)
}

@Test func localDownloadReplacesThePrivateFileAndKeepsItPrivate() async throws {
    let base = try temp()
    defer { try? FileManager.default.removeItem(at: base) }
    let source = base.appendingPathComponent("source"), target = base.appendingPathComponent("target")
    try put("content\n", source)
    try put("", target)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    let fs = LocalFS(root: base)
    try await fs.download(source.path, to: target)
    #expect(text(target) == "content\n")
    #expect(try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int == 0o600)
    // A failure leaves the destination as it was and nothing beside it.
    await #expect(throws: (any Error).self) { try await fs.download(base.path + "/nope", to: target) }
    #expect(text(target) == "content\n")
    #expect(try FileManager.default.contentsOfDirectory(atPath: base.path).sorted() == ["source", "target"])
}

/// A repository with one committed file and a staged change to it.
private func stagedRepo(_ base: URL) throws -> URL {
    let repo = base.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try git(repo, "init", "-q", "-b", "main")
    try put("one\n", repo.appendingPathComponent("a.txt"))
    try git(repo, "add", "-A")
    try git(repo, "commit", "-qm", "first")
    try put("staged content\n", repo.appendingPathComponent("a.txt"))
    try git(repo, "add", "a.txt")
    return repo
}

@Test func discardStopsWhenTheStagedCopyCannotBeBackedUp() async throws {
    let base = try temp()
    defer { try? FileManager.default.removeItem(at: base) }
    let repo = try stagedRepo(base), a = repo.appendingPathComponent("a.txt")
    var reader = ChangesReader(git: client, backups: base.appendingPathComponent("backups"))
    let file = try #require(try await reader.read(repo.path, scope: .workingTree).files.first)
    func index() async throws -> String {
        String(decoding: try await client.git(repo.path, ["ls-files", "-s"]).out, as: UTF8.self)
    }
    let before = try await index()

    reader.blobCap = 4
    await #expect(throws: GitError.self) { try await reader.discard(repo.path, file: file) }
    #expect(text(a) == "staged content\n")
    #expect(try await index() == before)

    // The staged object is unreadable.
    reader.blobCap = 1 << 20
    let hash = String(before.split(separator: " ")[1])
    try FileManager.default.removeItem(atPath: repo.path + "/.git/objects/\(hash.prefix(2))/\(hash.dropFirst(2))")
    await #expect(throws: GitError.self) { try await reader.discard(repo.path, file: file) }
    #expect(text(a) == "staged content\n")
    #expect(try await index() == before)
}

@Test func discardIsRefusedWhereTheRepositoryFiltersFiles() async throws {
    let base = try temp()
    defer { try? FileManager.default.removeItem(at: base) }
    let repo = try stagedRepo(base), a = repo.appendingPathComponent("a.txt")
    try git(repo, "config", "filter.crypt.clean", "tr a-z A-Z")
    try git(repo, "config", "filter.crypt.smudge", "tr A-Z a-z")
    try put("* filter=crypt\n", repo.appendingPathComponent(".git/info/attributes"))
    let backups = base.appendingPathComponent("backups")
    let reader = ChangesReader(git: client, backups: backups)
    let file = ChangedFile(path: "a.txt", oldPath: nil, kind: .modified, added: 1, removed: 1, isBinary: false,
                           staged: true, unstaged: false)
    await #expect(throws: GitError.self) { try await reader.discard(repo.path, file: file) }
    #expect(text(a) == "staged content\n")
    #expect(!FileManager.default.fileExists(atPath: backups.path))
}
