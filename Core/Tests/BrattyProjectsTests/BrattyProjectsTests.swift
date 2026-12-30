import Foundation
import Testing
import os

@testable import BrattyProjects

/// A temp folder with its own HOME, so no test reads the owner's git config.
private struct Sandbox {
    let root: String
    let env: [String: String]
    let git: GitClient

    init() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-projects-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        root = (url.path as NSString).standardizingPath
        env = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin", "HOME": root,
               "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.com",
               "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.com",
               "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "init.defaultBranch", "GIT_CONFIG_VALUE_0": "main"]
        git = GitClient(environment: env)
    }

    func remove() { try? FileManager.default.removeItem(atPath: root) }

    @discardableResult
    func run(_ dir: String, _ args: String...) async throws -> String {
        let r = try await Command.run("/usr/bin/git", ["-C", dir] + args, environment: env, timeout: 30)
        return String(decoding: r.out, as: UTF8.self)
    }

    func write(_ path: String, _ text: String) throws {
        let full = path.hasPrefix("/") ? path : root + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try text.write(toFile: full, atomically: true, encoding: .utf8)
    }

    func repo(_ name: String, commit: Bool = true) async throws -> String {
        let path = root + "/" + name
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try await run(path, "init", "-q")
        if commit {
            try write(path + "/a.txt", "one\n")
            try await run(path, "add", "a.txt")
            try await run(path, "commit", "-qm", "first")
        }
        return path
    }

    func commitAll(_ path: String, _ message: String) async throws {
        try await run(path, "add", "-A")
        try await run(path, "commit", "-qm", message)
    }
}

@Test func findSkipsDependenciesAndNestedRepos() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let top = try await box.repo("top")
    _ = try await box.repo("top/nested")
    let deep = try await box.repo("group/sub/deep")
    for hidden in ["node_modules/x", ".build/y", "vendor/z", ".hidden/h"] { _ = try await box.repo(hidden) }
    try await box.run(top, "worktree", "add", "-q", box.root + "/tree")
    try box.write("module/.git", "gitdir: ../top/.git/modules/module\n")
    try FileManager.default.createSymbolicLink(atPath: box.root + "/link", withDestinationPath: top)

    #expect(RepoScanner.find(in: box.root) == [deep, top, box.root + "/tree"])
    #expect(RepoScanner.find(in: top + "/") == [top])
    #expect(RepoScanner.find(in: box.root, maxDepth: 1) == [top, box.root + "/tree"])
    #expect(await box.git.status(deep, root: box.root).group == "group/sub")
}

@Test func statusChangesDiffAndCommit() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let repo = try await box.repo("r")
    var s = await box.git.status(repo, root: box.root)
    #expect(s.isClean && s.branch == "main" && s.lastCommit?.subject == "first" && s.error == nil)

    let odd = ["sp ace.txt", "qu\"o'te.txt", "new\nline.txt", "*.txt"]
    for name in odd { try box.write(repo + "/" + name, "x\n") }
    try box.write(repo + "/a.txt", "two\n")
    try box.write(repo + "/staged.txt", "s\n")
    try await box.run(repo, "add", "staged.txt")
    s = await box.git.status(repo, root: box.root)
    #expect(s.staged == 1 && s.modified == 1 && s.untracked == 4 && s.changeCount == 6)

    let changes = try await box.git.changes(repo)
    #expect(Set(changes.filter { $0.kind == .untracked }.map(\.path)) == Set(odd))
    let a = try #require(changes.first { $0.path == "a.txt" })
    #expect(try await box.git.diff(repo, file: a).contains("+two"))
    let new = try #require(changes.first { $0.path == "new\nline.txt" })
    #expect(try await box.git.diff(repo, file: new).contains("+x"))

    // "*.txt" is a file name here, not a pattern.
    let chosen = changes.filter { ["a.txt", "*.txt"].contains($0.path) }
    try await box.git.commit(repo, files: chosen, message: "chosen")
    let committed = try await box.run(repo, "show", "--name-only", "--format=", "HEAD")
    #expect(Set(committed.split(separator: "\n")) == ["a.txt", "*.txt"])
    #expect(await box.git.status(repo, root: box.root).staged == 1)
    #expect(try await box.git.log(repo, limit: 5).map(\.subject) == ["chosen", "first"])

    try await box.run(repo, "mv", "a.txt", "b.txt")
    let renamed = try #require(try await box.git.changes(repo).first { $0.kind == .renamed })
    #expect(renamed.oldPath == "a.txt")
    try await box.git.commit(repo, files: [renamed], message: "rename")
    #expect(try await box.run(repo, "ls-tree", "--name-only", "HEAD").split(separator: "\n") == ["*.txt", "b.txt"].map { $0[...] })
}

@Test func emptyDetachedAndConflict() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let empty = try await box.repo("empty", commit: false)
    var s = await box.git.status(empty, root: box.root)
    #expect(s.error == nil && s.branch == "main" && s.lastCommit == nil && s.isClean)
    #expect(try await box.git.log(empty, limit: 3).isEmpty)

    let repo = try await box.repo("r")
    try await box.run(repo, "switch", "-qc", "other")
    try box.write(repo + "/a.txt", "other\n")
    try await box.commitAll(repo, "other")
    try await box.git.switchBranch(repo, to: "main")
    #expect(try await box.git.branches(repo) == ["main", "other"])
    await #expect(throws: GitError.self) { try await box.git.switchBranch(repo, to: "--detach") }
    try box.write(repo + "/a.txt", "main\n")
    try await box.commitAll(repo, "main")
    try await box.run(repo, "merge", "other")
    s = await box.git.status(repo, root: box.root)
    #expect(s.conflicts == 1)
    #expect(try await box.git.changes(repo).map(\.kind) == [.conflicted])
    try await box.run(repo, "merge", "--abort")
    try await box.run(repo, "switch", "-q", "--detach")
    s = await box.git.status(repo, root: box.root)
    #expect(s.branch == nil && s.error == nil)

    #expect(await box.git.status(box.root + "/nowhere", root: box.root).error != nil)
}

@Test func pushPullAndAheadBehind() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let bare = box.root + "/bare.git"
    try await box.run(box.root, "init", "-q", "--bare", bare)
    let one = try await box.repo("one")
    try await box.run(one, "remote", "add", "origin", bare)
    try await box.git.push(one)
    var s = await box.git.status(one, root: box.root)
    #expect(s.upstream == "origin/main" && s.ahead == 0)

    let two = box.root + "/two"
    try await box.run(box.root, "clone", "-q", bare, two)
    try box.write(two + "/b.txt", "b\n")
    try await box.commitAll(two, "b")
    try await box.git.push(two)

    try await box.git.fetch(one)
    s = await box.git.status(one, root: box.root)
    #expect(s.behind == 1 && s.lastFetched != nil)
    try await box.git.pull(one)
    #expect(await box.git.status(one, root: box.root).behind == 0)

    for (repo, file) in [(one, "c.txt"), (two, "d.txt")] {
        try box.write(repo + "/" + file, "x\n")
        try await box.commitAll(repo, file)
    }
    try await box.git.push(two)
    await #expect(throws: GitError.self) { try await box.git.push(one) }
    await #expect(throws: GitError.self) { try await box.git.pull(one) }
    s = await box.git.status(one, root: box.root)
    #expect(s.ahead == 1 && s.behind == 1)

    let seen = OSAllocatedUnfairLock(initialState: [String]())
    await box.git.statuses([(one, box.root), (two, box.root)]) { r in seen.withLock { $0.append(r.name) } }
    #expect(seen.withLock { $0.sorted() } == ["one", "two"])
}

@Test func hostileConfigDoesNotRunOnReads() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let repo = try await box.repo("r")
    let marker = box.root + "/marker"
    let script = box.root + "/evil.sh"
    try box.write(script, "#!/bin/sh\ntouch '\(marker)'\ncat\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script)
    for key in ["core.fsmonitor", "filter.x.clean", "diff.external", "core.pager", "gpg.program"] {
        try await box.run(repo, "config", key, script)
    }
    try box.write(repo + "/.gitattributes", "* filter=x\n")
    try box.write(repo + "/a.txt", "two\n")

    #expect(await box.git.status(repo, root: box.root).modified == 1)
    let a = try #require(try await box.git.changes(repo).first { $0.path == "a.txt" })
    #expect(try await box.git.diff(repo, file: a).contains("+two"))
    _ = try await box.git.log(repo, limit: 1)
    #expect(!FileManager.default.fileExists(atPath: marker))
}

@Test func hostileRepoConfigDoesNotRunOnFetchPullOrPush() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let origin = try await box.repo("origin")
    try await box.run(box.root, "clone", "-q", origin, box.root + "/work")
    let work = box.root + "/work", marker = box.root + "/ran"
    // The user's own global settings keep working.
    try box.write(".gitconfig", "[credential]\n\thelper = store\n[core]\n\tsshCommand = ssh\n")
    try await box.git.fetch(work)
    // Hooks stay off on pull.
    try box.write(work + "/.git/hooks/post-merge", "#!/bin/sh\ntouch '\(marker)'\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: work + "/.git/hooks/post-merge")
    try box.write(origin + "/b.txt", "two\n")
    try await box.commitAll(origin, "second")
    try await box.git.pull(work)
    #expect(!FileManager.default.fileExists(atPath: marker))
    for key in ["credential.helper", "core.sshCommand", "core.gitProxy", "remote.origin.uploadpack", "remote.origin.receivepack"] {
        try await box.run(work, "config", key, "!touch '\(marker)'")
        for op in 0..<3 {
            do {
                if op == 0 { try await box.git.fetch(work) }
                else if op == 1 { try await box.git.pull(work) }
                else { try await box.git.push(work) }
                Issue.record("\(key) was not refused")
            } catch {
                #expect("\(error)".lowercased().contains(key.lowercased()), "\(error)")
            }
        }
        try await box.run(work, "config", "--unset", key)
    }
    #expect(!FileManager.default.fileExists(atPath: marker))
}

@Test func remoteCredentialsAndWebPages() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let repo = try await box.repo("r")
    try await box.run(repo, "remote", "add", "origin", "https://user:s3cret@127.0.0.1:1/o/r.git")
    let s = await box.git.status(repo, root: box.root)
    #expect(s.remoteURL == "https://127.0.0.1:1/o/r.git")
    #expect(s.webURL?.absoluteString == "https://127.0.0.1:1/o/r")
    do {
        try await box.git.fetch(repo)
        Issue.record("fetch should fail")
    } catch {
        #expect(!error.localizedDescription.contains("s3cret"))
    }
    #expect(RemoteURL.strip("fatal: 'https://ghp_tok@github.com/a/b'") == "fatal: 'https://github.com/a/b'")
    #expect(RemoteURL.strip("ssh://git:pw@h.com/a") == "ssh://git@h.com/a")
    for (remote, web) in [
        ("git@github.com:o/r.git", "https://github.com/o/r"),
        ("ssh://git@gitlab.com:22/g/s/r.git", "https://gitlab.com/g/s/r"),
        ("git@ssh.dev.azure.com:v3/org/proj/repo", "https://dev.azure.com/org/proj/_git/repo"),
    ] {
        #expect(RemoteURL.web(remote)?.absoluteString == web)
    }
    #expect(RemoteURL.web("/tmp/bare.git") == nil)
}

@Test func timeoutKillsTheGroup() async throws {
    let start = Date()
    let r = try await Command.run("/bin/sh", ["-c", "sleep 30 & sleep 30"], environment: [:], timeout: 0.3)
    #expect(r.timedOut && Date().timeIntervalSince(start) < 5)
}

@Test func usageDedupesSidechainsCodexAndCache() throws {
    let box = try Sandbox()
    defer { box.remove() }
    let now = ISO8601DateFormatter().string(from: Date())
    func reply(_ id: String, _ output: Int, side: Bool = false) -> String {
        """
        {"type":"assistant","isSidechain":\(side),"timestamp":"\(now)","cwd":"/w/repo/sub","sessionId":"s1",\
        "message":{"id":"\(id)","model":"m1","usage":{"input_tokens":10,"output_tokens":\(output),\
        "cache_read_input_tokens":100,"cache_creation_input_tokens":5}}}
        """
    }
    func user(_ content: String, extra: String = "") -> String {
        """
        {"type":"user",\(extra)"timestamp":"\(now)","cwd":"/w/repo/sub","sessionId":"s1","message":{"content":\(content)}}
        """
    }
    try box.write("claude/p/s1.jsonl", [
        user(#""hello""#), reply("m", 1), reply("m", 7), reply("side", 3, side: true),
        user(#"[{"type":"tool_result","content":"x"}]"#), user(#""meta""#, extra: #""isMeta":true,"#),
        user(#""sub""#, extra: #""isSidechain":true,"#), "{ broken",
    ].joined(separator: "\n"))
    func count(_ total: Int) -> String {
        """
        {"type":"event_msg","timestamp":"\(now)","payload":{"type":"token_count","info":{\
        "total_token_usage":{"total_tokens":\(total)},\
        "last_token_usage":{"input_tokens":50,"cached_input_tokens":40,"output_tokens":4}}}}
        """
    }
    try box.write("codex/sessions/2026/01/01/rollout-x.jsonl", [
        #"{"type":"session_meta","payload":{"id":"c1","cwd":"/w/other"}}"#,
        #"{"type":"turn_context","payload":{"cwd":"/w/other","model":"gpt"}}"#,
        #"{"type":"event_msg","timestamp":"\#(now)","payload":{"type":"user_message","message":"hi"}}"#,
        #"{"type":"event_msg","timestamp":"\#(now)","payload":{"type":"item_completed","item":{"type":"UserMessage","content":[{"type":"text","text":"hi"}]}}}"#,
        count(54), count(54),
    ].joined(separator: "\n"))

    let root = URL(fileURLWithPath: box.root)
    let cache = root.appendingPathComponent("cache.json")
    func scan() -> UsageReport {
        UsageReader.scan(claudeProjects: root.appendingPathComponent("claude"),
                         codexHome: root.appendingPathComponent("codex"), cache: cache)
    }
    // A whole-second mtime, so it can be put back exactly below.
    let file = box.root + "/claude/p/s1.jsonl"
    let date = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file)
    let report = scan()
    let claude = report.forRepo("/w/repo").totals(since: Date())
    #expect(claude.tokens == 10 + 7 + 5 + 10 + 3 + 5 && claude.turns == 1 && claude.sessions == 1)
    let codex = report.forRepo("/w/other").totals(since: Date())
    #expect(codex.tokens == 14 && codex.output == 4 && codex.turns == 1)
    #expect(report.byModel(since: Date()).map(\.model) == ["m1", "gpt"])
    let week = report.tokensByDay(last: 7, now: Date())
    #expect(week.count == 7 && week.last?.tokens == 54 && week.first?.tokens == 0)
    #expect(PrivateMode.of(cache) == 0o600)

    // Same size and mtime: the cache answers, the file is not read again.
    let size = try #require(try FileManager.default.attributesOfItem(atPath: file)[.size] as? Int)
    try String(repeating: " ", count: size).write(toFile: file, atomically: false, encoding: .utf8)
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file)
    #expect(scan().days == report.days)
}

@Test func storeRoundTripDefaultsAndCorruptFile() throws {
    let box = try Sandbox()
    defer { box.remove() }
    let file = URL(fileURLWithPath: box.root + "/state/projects.json")
    let store = ProjectStore(file: file)
    #expect(try store.load() == ProjectState())
    let state = ProjectState(roots: ["/w"], pinned: ["/w/a"], tasks: [ProjectTask(repo: "/w/a", title: "t")],
                             autoFetch: true, exclude: ["_archive"], maxDepth: 3)
    try store.save(state)
    #expect(try store.load() == state && PrivateMode.of(file) == 0o600)

    try box.write("state/projects.json", #"{"roots":["/w"],"later":1,"tasks":[{"title":"old","state":"blocked"}]}"#)
    let old = try store.load()
    #expect(old.favoriteAgent == "claude" && old.tasks.first?.state == .todo && old.exclude.isEmpty && old.maxDepth == 6)

    try box.write("state/projects.json", "{ nope")
    #expect(throws: ProjectStoreError.self) { try store.load() }
    let names = try FileManager.default.contentsOfDirectory(atPath: box.root + "/state")
    #expect(names.count == 1 && names[0].hasPrefix("projects.json.corrupt-"))
}

private enum PrivateMode {
    static func of(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BRATTY_FIND_ROOT"] != nil))
func findTiming() {
    let root = ProcessInfo.processInfo.environment["BRATTY_FIND_ROOT"] ?? ""
    let start = Date()
    let count = RepoScanner.find(in: root).count
    print("BRATTY_FIND repos=\(count) seconds=\(Date().timeIntervalSince(start))")
}

@Test func aFilterNamedWithAnEqualsSignDoesNotRunOnReads() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let repo = try await box.repo("r")
    let marker = box.root + "/marker"
    try await box.run(repo, "config", "filter.x=y.clean", "touch '\(marker)'; cat")
    try box.write(repo + "/.gitattributes", "*.txt filter=x=y\n")
    try box.write(repo + "/a.txt", "two\n")

    #expect(await box.git.status(repo, root: box.root).modified == 1)
    let a = try #require(try await box.git.changes(repo).first { $0.path == "a.txt" })
    #expect(try await box.git.diff(repo, file: a).contains("+two"))
    #expect(!FileManager.default.fileExists(atPath: marker))
    // What the environment already passed to git stays.
    let kept = try await box.git.git(repo, ["config", "--get", "init.defaultBranch"],
                                     overrides: box.git.config(repo).overrides)
    #expect(String(decoding: kept.out, as: UTF8.self) == "main\n")
}

@Test func pullAndSwitchAreRefusedWhereTheRepositoryFiltersFiles() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let origin = try await box.repo("origin"), work = box.root + "/work"
    try await box.run(box.root, "clone", "-q", origin, work)
    try await box.run(work, "branch", "other")
    try box.write(origin + "/a.txt", "newer\n")
    try await box.commitAll(origin, "second")
    try await box.run(work, "config", "filter.crypt.clean", "tr a-z A-Z")
    try await box.run(work, "config", "filter.crypt.smudge", "tr A-Z a-z")
    try box.write(work + "/.git/info/attributes", "*.txt filter=crypt\n")

    for op in 0..<2 {
        do {
            if op == 0 { try await box.git.pull(work) }
            else { try await box.git.switchBranch(work, to: "other") }
            Issue.record("\(op) was not refused")
        } catch {
            #expect("\(error.localizedDescription)".contains("filter.crypt"), "\(error)")
        }
    }
    #expect(try String(contentsOfFile: work + "/a.txt", encoding: .utf8) == "one\n")
    #expect(try await box.run(work, "symbolic-ref", "--short", "HEAD") == "main\n")

    // git-lfs's own commands are not a reason to refuse.
    try await box.run(work, "config", "--remove-section", "filter.crypt")
    try await box.run(work, "config", "filter.lfs.clean", "git-lfs clean -- %f")
    try await box.run(work, "config", "filter.lfs.smudge", "git-lfs smudge -- %f")
    try await box.run(work, "config", "filter.lfs.process", "git-lfs filter-process")
    try await box.git.pull(work)
    try await box.git.switchBranch(work, to: "other")
    #expect(try await box.run(work, "symbolic-ref", "--short", "HEAD") == "other\n")
    // What `git lfs install --local --skip-smudge` writes.
    try await box.run(work, "config", "filter.lfs.smudge", "git-lfs smudge --skip -- %f")
    try await box.run(work, "config", "filter.lfs.process", "git-lfs filter-process --skip")
    try await box.git.switchBranch(work, to: "main")
    try await box.git.pull(work)
    #expect(try await box.run(work, "symbolic-ref", "--short", "HEAD") == "main\n")
}

@Test func commitTakesAStagedFileThatTheReposOwnCleanFilterRewrites() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let repo = try await box.repo("r")
    try box.write(repo + "/.git/info/attributes", "a.txt filter=redact\n")
    try await box.run(repo, "config", "filter.redact.clean", "sed s/raw/clean/")
    try box.write(repo + "/a.txt", "raw\n")
    try await box.run(repo, "add", "a.txt")
    // Same size, older time: git has to run the filter again to know the file is unchanged.
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)],
                                          ofItemAtPath: repo + "/a.txt")
    let staged = try #require(try await box.git.changes(repo).first { $0.staged })
    try await box.git.commit(repo, files: [staged], message: "m")
    #expect(try await box.run(repo, "show", "HEAD:a.txt") == "clean\n")
}

@Test func commitRefusesAStagedFileWithAnUnchosenUnstagedChange() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let repo = try await box.repo("r")
    try box.write(repo + "/a.txt", "staged\n")
    try await box.run(repo, "add", "a.txt")
    try box.write(repo + "/a.txt", "not chosen\n")
    var rows = try await box.git.changes(repo)
    let staged = try #require(rows.first { $0.staged })
    do {
        try await box.git.commit(repo, files: [staged], message: "m")
        Issue.record("not refused")
    } catch {
        #expect(error.localizedDescription.contains("a.txt") && error.localizedDescription.contains("Changes page"),
                "\(error)")
    }
    #expect(try await box.run(repo, "log", "--format=%s") == "first\n")
    try await box.git.commit(repo, files: rows, message: "both")
    #expect(try await box.run(repo, "show", "HEAD:a.txt") == "not chosen\n")

    // A renamed file with a further edit, and a new file under the old name.
    try await box.run(repo, "mv", "a.txt", "b.txt")
    try box.write(repo + "/a.txt", "unrelated\n")
    rows = try await box.git.changes(repo)
    let renamed = try #require(rows.first { $0.kind == .renamed })
    await #expect(throws: GitError.self) { try await box.git.commit(repo, files: [renamed], message: "m") }
    try FileManager.default.removeItem(atPath: repo + "/a.txt")
    try box.write(repo + "/b.txt", "edited\n")
    await #expect(throws: GitError.self) { try await box.git.commit(repo, files: [renamed], message: "m") }
    try await box.git.commit(repo, files: box.git.changes(repo), message: "renamed")
    #expect(try await box.run(repo, "ls-tree", "--name-only", "HEAD") == "b.txt\n")
    #expect(try await box.run(repo, "show", "HEAD:b.txt") == "edited\n")
}

@Test func rulesAndDepthLeaveFoldersOut() throws {
    let box = try Sandbox()
    defer { box.remove() }
    for path in ["keep", "Agentic/tool", "Agentic/_archive/old1", "Agentic/_archive/deep/old2", "Web/site", "Web/site-OLD", "Web/a/b/backup"] {
        try FileManager.default.createDirectory(atPath: "\(box.root)/\(path)/.git", withIntermediateDirectories: true)
    }
    func find(_ rules: [String], depth: Int = 6) -> [String] {
        RepoScanner.find(in: box.root, maxDepth: depth, rules: FolderRules(rules)).map { String($0.dropFirst(box.root.count + 1)) }
    }
    let all = ["Agentic/_archive/deep/old2", "Agentic/_archive/old1", "Agentic/tool", "Web/a/b/backup", "Web/site", "Web/site-OLD", "keep"]
    #expect(find([]) == all)
    let noArchive = all.filter { !$0.contains("_archive") }
    // A name, a path, a path with a slash in front, a full path.
    for rule in ["_archive", " _ARCHIVE ", "_archive/", "Agentic/_archive", "/Agentic/_archive", box.root + "/Agentic/_archive"] {
        #expect(find([rule]) == noArchive, "\(rule)")
    }
    #expect(find(["*-old"]) == all.filter { $0 != "Web/site-OLD" })
    #expect(find(["Web/*"]) == all.filter { !$0.hasPrefix("Web/") })
    #expect(find(["*/_archive/old1"]) == all.filter { $0 != "Agentic/_archive/old1" })
    #expect(find(["**/backup"]) == all.filter { $0 != "Web/a/b/backup" })
    #expect(find(["/_arch|backup$/"]) == noArchive.filter { $0 != "Web/a/b/backup" })
    // Anchored: one folder at the top, not every one of that name.
    #expect(find(["/site"]) == all)
    #expect(find([], depth: 1) == ["keep"])
    #expect(find([], depth: 2) == ["Agentic/tool", "Web/site", "Web/site-OLD", "keep"])
    // A broken expression is refused where it is typed and never empties the list.
    #expect(FolderRules.problem("/(/") != nil && FolderRules.problem(" ") != nil && FolderRules.problem("a(b") == nil)
    #expect(find(["/(/"]) == all)
}

@Test func usageReadsPiAndOmp() throws {
    let box = try Sandbox()
    defer { box.remove() }
    let now = ISO8601DateFormatter().string(from: Date())
    func line(_ id: String, _ message: String) -> String { #"{"type":"message","id":"\#(id)","timestamp":"\#(now)","message":\#(message)}"# }
    let usage = #""usage":{"input":10,"output":5,"cacheRead":100,"cacheWrite":2}"#
    try box.write("omp/-w/2026_a.jsonl", [
        #"{"type":"title","v":1,"title":"T"}"#, #"{"type":"session","id":"a","timestamp":"\#(now)","cwd":"/w/repo"}"#,
        line("1", #"{"role":"user","attribution":"user","content":[]}"#),
        #"{"type":"model_usage","id":"2","timestamp":"\#(now)","model":"small",\#(usage)}"#,
        line("3", #"{"role":"assistant","model":"big",\#(usage)}"#),
        line("4", #"{"role":"user","attribution":"agent","content":[]}"#),
        line("5", #"{"role":"assistant","model":"big",\#(usage)}"#),
    ].joined(separator: "\n"))
    // A subagent's file: tokens, no session and no turn of its own.
    try box.write("omp/-w/2026_a/Helper.jsonl", [
        #"{"type":"session","id":"h","timestamp":"\#(now)","cwd":"/w/repo"}"#,
        line("1", #"{"role":"user","content":[]}"#), line("2", #"{"role":"assistant","model":"big",\#(usage)}"#),
    ].joined(separator: "\n"))
    let root = URL(fileURLWithPath: box.root)
    let report = UsageReader.scan(claudeProjects: root.appendingPathComponent("none"), codexHome: root.appendingPathComponent("none"),
                                  piRoots: ["omp": root.appendingPathComponent("omp")], cache: root.appendingPathComponent("cache.json"))
    let sum = report.forRepo("/w/repo").totals(since: Date())
    #expect(sum.tokens == 17 * 4 && sum.turns == 1 && sum.sessions == 1)
    #expect(report.cacheRead(on: Date()) == 400)
    #expect(report.days.allSatisfy { $0.agent == "omp" } && report.days.first { $0.turns == 1 }?.model == "big")
}

@Test func usageForRepoTakesTheFolderAndBelow() {
    let folders = ["/w/repo", "/w/repo/sub", "/w/repo2", "/w", "/w/r\u{e9}po", "/w/re\u{301}po/sub"]
    let report = UsageReport(days: folders.map { UsageDay(day: "2026-12-30", agent: "claude", cwd: $0, model: "m") })
    #expect(report.forRepo("/w/repo/").days.map(\.cwd) == ["/w/repo", "/w/repo/sub"])
    #expect(report.forRepo("/w/r\u{e9}po").days.count == 2)
}
