import Foundation
import Testing
@testable import BrattySessions

/// pi and omp sessions in History: indexing, titles, appended turns, resume, Trash limits.
@Suite struct PiSessionTests {
    static let ompID = "01a2c159-ba09-74cc-9173-4995a55e8f08", piID = "01a2c10e-6611-74f2-97cd-7c3d91b0a88b"

    static func session(_ id: String, title: String? = nil) -> String {
        let name = title.map { #","title":"\#($0)""# } ?? ""
        return #"{"type":"session","version":3,"id":"\#(id)","timestamp":"2026-10-01T01:00:00.000Z","cwd":"/Users/me/shop"\#(name)}"#
    }
    static func message(_ id: String, _ role: String, _ text: String, extra: String = "") -> String {
        #"{"type":"message","id":"\#(id)","timestamp":"2026-10-01T01:00:0\#(id).000Z","message":{"role":"\#(role)"\#(extra),"content":[{"type":"text","text":"\#(text)"}]}}"#
    }

    @Test func indexesPiAndOmp() throws {
        let env = try Env()
        let omp = env.root.appendingPathComponent("omp"), pi = env.root.appendingPathComponent("pi")
        func write(_ root: URL, _ path: String, _ lines: [String]) throws -> URL {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
            return url
        }
        let file = try write(omp, "-shop/2026-10-01T01-00-00-000Z_\(Self.ompID).jsonl", [
            #"{"type":"title","v":1,"title":"First name","pad":"  "}"#, Self.session(Self.ompID, title: "First name"),
            Self.message("1", "user", "fix the refund", extra: #","attribution":"user""#),
            Self.message("2", "assistant", "looking"), Self.message("3", "assistant", "refund fixed"),
            Self.message("4", "user", "a reminder from the harness", extra: #","attribution":"agent""#),
        ])
        // Not sessions of their own.
        _ = try write(omp, "-shop/2026-10-01T01-00-00-000Z_\(Self.ompID)/__advisor.jsonl", [Self.session(Self.piID)])
        let piFile = try write(pi, "--Users-me-shop--/2026-10-01T01-00-00-000Z_\(Self.piID).jsonl",
                               [Self.session(Self.piID), Self.message("1", "user", "hello pi")])
        func index() throws -> SessionIndex {
            try SessionIndex(databaseURL: env.dbURL, projectsRoot: env.projects, archiveDirectory: env.archive, piRoots: [.omp: omp, .pi: pi])
        }
        let idx = try index()
        #expect(try idx.refresh().reindexed == 2)
        let first = try #require(try idx.session(Self.ompID))
        #expect(first.agent == .omp && first.title == "First name" && first.cwd == "/Users/me/shop" && first.turnCount == 1)
        #expect(first.firstPrompt == "fix the refund")
        #expect(try idx.search("refund fixed").map(\.session.id) == [Self.ompID])
        #expect(try idx.session(Self.piID)?.title == nil && idx.session(Self.piID)?.agent == .pi)
        #expect(try idx.resumeInfo(Self.ompID).arguments == ["omp", "--resume", file.path])
        #expect(try idx.resumeInfo(Self.piID).arguments == ["pi", "--session", piFile.path])

        let h = try FileHandle(forWritingTo: file)
        try h.seekToEnd()
        try h.write(contentsOf: Data(([#"{"type":"title_change","id":"5","timestamp":"2026-10-01T01:00:05.000Z","title":"Second name"}"#,
                                       Self.message("6", "user", "and a test")].joined(separator: "\n") + "\n").utf8))
        try h.close()
        #expect(try idx.refresh().appended == 1)
        let grown = try #require(try idx.session(Self.ompID))
        #expect(grown.turnCount == 2 && grown.title == "Second name" && grown.firstPrompt == "fix the refund")
        #expect(try idx.refresh().unchanged == 2)
        #expect(try idx.archiveAll() == 0)

        // An index opened without these agents leaves their sessions alone.
        let other = try SessionIndex(databaseURL: env.dbURL, projectsRoot: env.projects, archiveDirectory: env.archive)
        #expect(try other.refresh().newlyMissing == 0)
    }
}
