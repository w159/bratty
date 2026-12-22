import Foundation
import Testing
@testable import BrattyTranscript

/// Context accounting: model and prompt size of the latest main-thread request.
/// Synthetic transcript only (field names confirmed against real Claude Code files, shapes only).
@Suite struct ContextAccountingTests {
    static func asst(_ uuid: String, _ parent: String, id: String, model: String, input: Int, read: Int,
                     create: Int, out: Int, side: Bool = false) -> String {
        #"{"parentUuid":"\#(parent)","isSidechain":\#(side),"sessionId":"S","type":"assistant","message":{"id":"\#(id)","model":"\#(model)","role":"assistant","content":[{"type":"text","text":"x"}],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":\#(create),"cache_read_input_tokens":\#(read),"output_tokens":\#(out)}},"uuid":"\#(uuid)","timestamp":"T"}"# + "\n"
    }

    static let user0 = #"{"parentUuid":null,"isSidechain":false,"sessionId":"S","type":"user","message":{"role":"user","content":"p0"},"uuid":"u0","timestamp":"T","turnOrigin":"human"}"# + "\n"
    static let boundary = #"{"parentUuid":null,"logicalParentUuid":"a2","isSidechain":false,"sessionId":"S","type":"system","subtype":"compact_boundary","content":"Conversation compacted","uuid":"c0","timestamp":"T"}"# + "\n"

    func temp(_ text: String) throws -> URL {
        let dir = TestTemp.dir("bratty-ctx")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("s.jsonl")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func latestMainThreadRequestWinsAndSidechainIsIgnored() throws {
        let text = Self.user0
            + Self.asst("a1", "u0", id: "m1", model: "model-a", input: 2, read: 100, create: 30, out: 10)
            + Self.asst("a2", "a1", id: "m2", model: "model-b", input: 3, read: 200, create: 40, out: 20)
            + Self.asst("s1", "a2", id: "m3", model: "side-model", input: 9, read: 9000, create: 9000, out: 500, side: true)
        let idx = TranscriptIndex(url: try temp(text))
        try idx.update()
        #expect(idx.lastModel == "model-b")
        #expect(idx.lastContextTokens == 243)
    }

    @Test func compactionClearsContextUntilNextReply() throws {
        let before = Self.user0
            + Self.asst("a1", "u0", id: "m1", model: "model-a", input: 2, read: 100, create: 30, out: 10)
            + Self.asst("a2", "a1", id: "m2", model: "model-a", input: 3, read: 200, create: 40, out: 20)
        let url = try temp(before + Self.boundary)
        let idx = TranscriptIndex(url: url)
        try idx.update()
        #expect(idx.lastContextTokens == nil)
        // Incremental: only the appended reply is parsed, and the fill is that reply's request.
        let h = try FileHandle(forWritingTo: url)
        try h.seekToEnd()
        try h.write(contentsOf: Data(Self.asst("a3", "c0", id: "m3", model: "model-a", input: 1, read: 5, create: 4, out: 6).utf8))
        try h.close()
        try idx.update()
        #expect(idx.fullReads == 1)
        #expect(idx.lastContextTokens == 10)
    }

    @Test func noUsageMeansNil() throws {
        let idx = TranscriptIndex(url: try temp(Fixtures.basic))
        try idx.update()
        #expect(idx.lastModel == nil)
        #expect(idx.lastContextTokens == nil)
    }
}
