import Foundation
import SQLite3
import Testing
@testable import BrattyHooks

/// Moving from lmux: the one-time copy of its state and settings, on temp folders and a throwaway
/// defaults domain.
@Suite struct LmuxImportTests {
    let fm = FileManager.default

    struct Fixture {
        var home: URL
        var old: URL
        var state: URL
        var domain: String
        var suite: String
        var defaults: UserDefaults
        var staging: URL { state.deletingLastPathComponent().appendingPathComponent("bratty.lmux-import") }
        func cleanUp() {
            UserDefaults.standard.removePersistentDomain(forName: domain)
            defaults.removePersistentDomain(forName: suite)
        }
    }

    func put(_ url: URL, _ text: String) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    func exists(_ url: URL) -> Bool { (try? fm.attributesOfItem(atPath: url.path)) != nil }

    func fixture() throws -> Fixture {
        let home = TestTemp.dir("lmux-import")
        let old = home.appendingPathComponent("Library/Application Support/lmux")
        try put(old.appendingPathComponent("layout.json"), "{\"version\":1}")
        try put(old.appendingPathComponent("settings.plist"), "settings")
        try put(old.appendingPathComponent("scrollback/a.txt"), "scroll")
        try put(old.appendingPathComponent("lmux.lock"), "")
        try put(home.appendingPathComponent(".config/lmux/config"), "theme = x\n")
        let id = UUID().uuidString
        let domain = "bratty.test.old.\(id)", suite = "bratty.test.new.\(id)"
        UserDefaults.standard.setPersistentDomain(["hooksOnboardingDone": true, "kept": "old"], forName: domain)
        let defaults = try #require(UserDefaults(suiteName: suite))
        return Fixture(home: home, old: old, state: home.appendingPathComponent("Library/Application Support/bratty"),
                       domain: domain, suite: suite, defaults: defaults)
    }

    /// `ask` defaults to Quit: a test that expects no question fails on the outcome.
    func run(_ f: Fixture, environment: [String: String] = [:],
             ask: (LmuxImport.Problem) -> LmuxImport.Choice = { _ in .quit }) -> LmuxImport.Outcome {
        LmuxImport.run(home: f.home, stateDir: f.state, domain: f.domain, defaults: f.defaults,
                       environment: environment, ask: ask)
    }

    /// Nothing of a copy is in place: no state (the app's lock aside), no staging folder, no settings.
    func expectNothingCopied(_ f: Fixture) {
        let left = (try? fm.contentsOfDirectory(atPath: f.state.path)) ?? []
        #expect(left.allSatisfy { $0 == "bratty.lock" })
        #expect(!exists(f.staging))
        #expect(f.defaults.object(forKey: "kept") == nil)
    }

    @Test func copiesStateAndSettingsOnceAndLeavesTheOriginal() throws {
        let f = try fixture()
        defer { f.cleanUp() }
        try put(f.state.appendingPathComponent("bratty.lock"), "")  // (the app holds its lock already)
        let fd = open(f.state.appendingPathComponent("bratty.lock").path, O_RDWR)
        defer { close(fd) }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        #expect(run(f) == .copied(notCopied: []))
        #expect(read(f.state.appendingPathComponent("layout.json")) == "{\"version\":1}")
        #expect(read(f.state.appendingPathComponent("settings.plist")) == "settings")
        #expect(read(f.state.appendingPathComponent("scrollback/a.txt")) == "scroll")
        #expect(read(f.state.appendingPathComponent(LmuxImport.markerName)) == "copied\n")
        #expect(read(f.home.appendingPathComponent(".config/bratty/config")) == "theme = x\n")
        #expect(!exists(f.state.appendingPathComponent("lmux.lock")))
        #expect(!exists(f.staging))
        #expect(f.defaults.bool(forKey: "hooksOnboardingDone"))
        #expect(read(f.old.appendingPathComponent("layout.json")) == "{\"version\":1}")
        // The lock the app holds is still the one at that path: a second launch must not get it.
        let second = open(f.state.appendingPathComponent("bratty.lock").path, O_RDWR)
        defer { close(second) }
        #expect(flock(second, LOCK_EX | LOCK_NB) != 0)
        try put(f.old.appendingPathComponent("later.txt"), "later")
        #expect(run(f) == .skipped)
        #expect(!exists(f.state.appendingPathComponent("later.txt")))
    }

    @Test func interruptedCopyIsTriedAgain() throws {
        let f = try fixture()
        defer { f.cleanUp() }
        // What a killed first start leaves: the app's lock and half a staging folder.
        try put(f.state.appendingPathComponent("bratty.lock"), "")
        try put(f.staging.appendingPathComponent("layout.json"), "{\"vers")
        // And one that stops halfway: a file that can't be read.
        let locked = f.old.appendingPathComponent("scrollback/a.txt")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        var told: [LmuxImport.Problem] = []
        #expect(run(f) { told.append($0); return .quit } == .quit)
        guard case .failed(let why)? = told.first else { Issue.record("not told what failed"); return }
        #expect(why.contains("a.txt"))
        expectNothingCopied(f)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)
        #expect(run(f) == .copied(notCopied: []))
        #expect(read(f.state.appendingPathComponent("layout.json")) == "{\"version\":1}")
        #expect(read(f.state.appendingPathComponent("scrollback/a.txt")) == "scroll")
    }

    @Test func writeErrorLeavesNothingThatLooksComplete() throws {
        let f = try fixture()
        defer { f.cleanUp() }
        let blocker = f.home.appendingPathComponent(".config/bratty")
        try put(blocker, "a file where the folder goes")
        var asked = 0
        let outcome = run(f) { problem in
            asked += 1
            guard case .failed = problem, asked == 1 else { return .quit }
            expectNothingCopied(f)
            try? fm.removeItem(at: blocker)
            return .tryAgain
        }
        #expect(asked == 1)
        #expect(outcome == .copied(notCopied: []))
        #expect(read(f.home.appendingPathComponent(".config/bratty/config")) == "theme = x\n")
    }

    @Test func runningLmuxIsAskedAboutBeforeAnythingIsWritten() throws {
        let f = try fixture()
        defer { f.cleanUp() }
        let fd = open(f.old.appendingPathComponent("lmux.lock").path, O_RDWR)
        defer { close(fd) }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        var told: [LmuxImport.Problem] = []
        let quit = run(f) { told.append($0); return .quit }
        #expect(quit == .quit)
        #expect(told == [.lmuxRunning])
        #expect(!exists(f.state))
        #expect(!exists(f.home.appendingPathComponent(".config/bratty")))
        expectNothingCopied(f)
        // Try Again after quitting lmux copies everything.
        let outcome = run(f) { _ in flock(fd, LOCK_UN); return .tryAgain }
        #expect(outcome == .copied(notCopied: []))
        #expect(read(f.state.appendingPathComponent("layout.json")) == "{\"version\":1}")
    }

    @Test func startWithoutCopyingIsRemembered() throws {
        let f = try fixture()
        defer { f.cleanUp() }
        let fd = open(f.old.appendingPathComponent("lmux.lock").path, O_RDWR)
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        #expect(run(f) { _ in .startWithoutCopying } == .declined)
        close(fd)
        #expect(read(f.state.appendingPathComponent(LmuxImport.markerName)) == "declined\n")
        #expect(!exists(f.state.appendingPathComponent("settings.plist")))
        var asked = false
        #expect(run(f) { _ in asked = true; return .quit } == .skipped)
        #expect(!asked)
        #expect(!exists(f.state.appendingPathComponent("layout.json")))
    }

    @Test func socketsStayBehindAndHugeFilesAreNamed() throws {
        let f = try fixture()
        defer { f.cleanUp() }
        let big = f.old.appendingPathComponent("big.bin")
        try put(big, "")
        try grow(big)
        #expect(mkfifo(f.old.appendingPathComponent("lmux.sock").path, 0o600) == 0)  // (not a regular file)
        #expect(run(f) == .copied(notCopied: ["big.bin (over 200 MB)"]))
        #expect(!exists(f.state.appendingPathComponent("big.bin")))
        #expect(!exists(f.state.appendingPathComponent("lmux.sock")))
    }

    func grow(_ url: URL) throws {
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: UInt64(LmuxImport.maxFileBytes) + 1)  // (sparse)
        try h.close()
    }

    @Test func aLargeHistoryIndexIsCopiedWithItsSideFiles() throws {
        let f = try fixture()
        defer { f.cleanUp() }
        let file = f.old.appendingPathComponent("sessions.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(file.path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "CREATE TABLE sessions(archive_path TEXT)", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        try grow(file)
        try put(f.old.appendingPathComponent("sessions.db-wal"), "")
        try put(f.old.appendingPathComponent("sessions.db-shm"), "")
        #expect(run(f) == .copied(notCopied: []))
        let size = try fm.attributesOfItem(atPath: f.state.appendingPathComponent("sessions.db").path)[.size] as? Int
        #expect((size ?? 0) > LmuxImport.maxFileBytes)
    }

    @Test func theHistoryFilesGoTogetherOrNotAtAll() throws {
        let f = try fixture()
        defer { f.cleanUp() }
        let outside = f.home.appendingPathComponent("elsewhere/wal")
        try put(outside, "wal")
        try put(f.old.appendingPathComponent("sessions.db"), "")
        try fm.createSymbolicLink(at: f.old.appendingPathComponent("sessions.db-wal"), withDestinationURL: outside)
        guard case .copied(let notCopied) = run(f) else { Issue.record("not copied"); return }
        #expect(notCopied.map { $0.prefix(while: { $0 != " " }) }.sorted() == ["sessions.db", "sessions.db-wal"])
        #expect(!exists(f.state.appendingPathComponent("sessions.db")))
        #expect(!exists(f.state.appendingPathComponent("sessions.db-wal")))
    }

    @Test func noLinkLeavesTheCopy() throws {
        let f = try fixture()
        defer { f.cleanUp() }
        let theirs = f.home.appendingPathComponent("elsewhere/theirs.txt")
        try put(theirs, "theirs")
        let link = { (name: String, to: String) in
            try fm.createSymbolicLink(atPath: f.old.appendingPathComponent(name).path, withDestinationPath: to)
        }
        try link("file-out", theirs.path)
        try link("folder-out", "../../../elsewhere")
        try link("chain", "file-out")
        try link("dangling", "/nowhere/at/all")
        try link("absolute-in", f.old.appendingPathComponent("scrollback/a.txt").path)
        try link("scrollback/relative-in", "../layout.json")
        guard case .copied(let notCopied) = run(f) else { Issue.record("not copied"); return }
        #expect(notCopied.map { $0.prefix(while: { $0 != " " }) }.sorted() == ["chain", "dangling", "file-out", "folder-out"])
        for name in ["file-out", "folder-out", "chain", "dangling"] {
            #expect(!exists(f.state.appendingPathComponent(name)), "\(name)")
        }
        // Links within the folder now point at the copies.
        try put(f.old.appendingPathComponent("scrollback/a.txt"), "lmux's")
        try put(f.old.appendingPathComponent("layout.json"), "lmux's")
        #expect(read(f.state.appendingPathComponent("absolute-in")) == "scroll")
        #expect(read(f.state.appendingPathComponent("scrollback/relative-in")) == "{\"version\":1}")
        #expect(read(theirs) == "theirs")
    }

    @Test func nothingWithOwnStateOrATestStateDir() throws {
        let f = try fixture()
        defer { f.cleanUp() }
        #expect(run(f, environment: ["BRATTY_STATE_DIR": f.state.path]) == .skipped)
        #expect(!exists(f.state))
        try put(f.state.appendingPathComponent("layout.json"), "mine")
        #expect(run(f) == .skipped)
        #expect(read(f.state.appendingPathComponent("layout.json")) == "mine")
        #expect(f.defaults.object(forKey: "kept") == nil)
    }

    @Test func valuesAlreadySetAreKept() throws {
        let f = try fixture()
        defer { f.cleanUp() }
        f.defaults.set("new", forKey: "kept")
        try put(f.home.appendingPathComponent(".config/bratty/config"), "mine\n")
        #expect(run(f) == .copied(notCopied: []))
        #expect(f.defaults.string(forKey: "kept") == "new")
        #expect(read(f.home.appendingPathComponent(".config/bratty/config")) == "mine\n")
    }

    @Test func theLinkTargetNamedAfterTheAppFollowsTheRename() throws {
        let f = try fixture()
        defer { f.cleanUp() }
        let old = try PropertyListSerialization.data(fromPropertyList: ["openLinksIn": "lmux"], format: .xml, options: 0)
        try old.write(to: f.old.appendingPathComponent("settings.plist"))
        #expect(run(f) == .copied(notCopied: []))
        let data = try Data(contentsOf: f.state.appendingPathComponent("settings.plist"))
        let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
        #expect(values == ["openLinksIn": "bratty"])
    }

    /// History keeps full paths to its archived transcripts: they follow the copy.
    @Test func archivePathsPointAtTheCopy() throws {
        let f = try fixture()
        defer { f.cleanUp() }
        let before = f.old.appendingPathComponent("archive/p/s.jsonl.lzfse").path
        var db: OpaquePointer?
        #expect(sqlite3_open(f.old.appendingPathComponent("sessions.db").path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "CREATE TABLE sessions(archive_path TEXT); INSERT INTO sessions VALUES('\(before)'),('/elsewhere')",
                             nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
        #expect(run(f) == .copied(notCopied: []))
        var copy: OpaquePointer?, statement: OpaquePointer?
        #expect(sqlite3_open(f.state.appendingPathComponent("sessions.db").path, &copy) == SQLITE_OK)
        defer { sqlite3_close(copy) }
        #expect(sqlite3_prepare_v2(copy, "SELECT archive_path FROM sessions ORDER BY rowid", -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        var paths: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW { paths.append(String(cString: sqlite3_column_text(statement, 0))) }
        #expect(paths == [f.state.appendingPathComponent("archive/p/s.jsonl.lzfse").path, "/elsewhere"])
    }
}
