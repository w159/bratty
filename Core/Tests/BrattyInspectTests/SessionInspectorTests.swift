import Foundation
import Testing
@testable import BrattyInspect
@testable import BrattyAgents

private func temp(_ name: String = "s.jsonl") throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "inspect-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appending(path: name)
}

private func line(_ o: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]), as: UTF8.self) + "\n"
}

private func write(_ url: URL, _ lines: [[String: Any]]) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(lines.map(line).joined().utf8).write(to: url)
}

private func append(_ url: URL, _ text: String) throws {
    let h = try FileHandle(forWritingTo: url)
    defer { try? h.close() }
    try h.seekToEnd()
    try h.write(contentsOf: Data(text.utf8))
}

private func at(_ second: Int) -> String { String(format: "2026-01-02T03:04:%02d.000Z", second) }

private func claudeUser(_ content: Any, _ s: Int) -> [String: Any] {
    ["type": "user", "timestamp": at(s), "sessionId": "abc", "cwd": "/w", "gitBranch": "main",
     "message": ["role": "user", "content": content]]
}

private func claudeReply(_ id: String, _ block: [String: Any], _ s: Int, model: String = "claude-sonnet-5-6") -> [String: Any] {
    ["type": "assistant", "timestamp": at(s),
     "message": ["id": id, "role": "assistant", "model": model, "content": [block],
                 "usage": ["input_tokens": 10, "output_tokens": 100, "cache_read_input_tokens": 1000,
                           "cache_creation_input_tokens": 200]]]
}

private func tool(_ id: String, _ name: String, _ input: [String: Any]) -> [String: Any] {
    ["type": "tool_use", "id": id, "name": name, "input": input]
}

private func result(_ id: String, _ text: String, error: Bool = false) -> [[String: Any]] {
    [["type": "tool_result", "tool_use_id": id, "content": text, "is_error": error]]
}

@Test func claudeSessionWithSubagent() async throws {
    let file = try temp("abc.jsonl")
    try write(file, [
        ["type": "attachment", "timestamp": at(0), "attachment": ["type": "instructions",
            "files": [["path": "/w/CLAUDE.md", "content": "Be brief."]]]],
        claudeUser("Fix it\nplease", 1),
        claudeReply("m1", ["type": "thinking", "thinking": "Look first."], 3),
        claudeReply("m1", tool("t1", "Bash", ["command": "curl -H 'Authorization: Bearer abcdefgh12345678' x"]), 4), // fake value, gitleaks:allow
        claudeUser(result("t1", "API_KEY=supersecretvalue", error: true), 6),
        claudeReply("m2", tool("t2", "TodoWrite", ["todos": [["content": "one", "status": "completed"]]]), 8),
        claudeUser(result("t2", "ok"), 8),
        claudeReply("m3", tool("t3", "Bash", ["command": "sleep 100", "run_in_background": true]), 9),
        claudeUser(result("t3", "Command running in background with ID: bg1"), 9),
    ])
    let sub = file.deletingPathExtension().appending(path: "subagents/agent-1.jsonl")
    try write(sub, [claudeUser("look", 2), claudeReply("s1", ["type": "text", "text": "done"], 5, model: "claude-unknown-9")])
    try Data(#"{"name":"explorer-x"}"#.utf8).write(to: sub.deletingPathExtension().appendingPathExtension("meta.json"))

    let inspector = SessionInspector(file: file, agent: .claude)
    let s = await inspector.refresh()
    #expect(s.conversations.map(\.name) == ["Main", "explorer-x"])
    #expect(s.conversations[1].parent == "main")
    let todo = try #require(await inspector.steps().first { $0.title == "To-do list" })
    #expect(todo.detail == "1 of 1 done")
    #expect(await inspector.stepContent(todo.id)?.input == "[x] one")
    #expect(s.overview.sessionID == "abc")
    #expect(s.overview.branch == "main")
    #expect(s.overview.files.count == 2)
    #expect(s.tasks.todos.map(\.status) == ["completed"])
    #expect(s.tasks.live.map(\.id) == ["bg1"])
    let known = try #require(s.overview.usage.first { $0.model == "claude-sonnet-5-6" })
    #expect(known.calls == 3)
    // 3 calls of 10 in, 100 out, 1000 read, 200 written at $2/$10/$0.10/$2.50 a million.
    #expect(abs(try #require(known.cost).usd - 3 * 0.00162) < 1e-9)
    #expect(s.overview.usage.first { $0.model == "claude-unknown-9" }?.cost == nil)

    let trace = await inspector.trace()
    #expect(trace.totals.runs == 1)
    #expect(trace.totals.modelCalls == 3)
    #expect(trace.totals.toolCalls == 3)
    #expect(trace.totals.errors == 1)
    #expect(trace.runs[0].title == "Fix it please")
    #expect(trace.runs[0].duration == 8)
    #expect(trace.runs[0].spans.first { $0.name == "Bash" }?.duration == 2)

    let steps = await inspector.steps()
    #expect(steps.map(\.kind) == [.thought, .command, .tool, .command])
    #expect(!steps[1].detail.contains("abcdefgh12345678"))
    try append(file, line(["type": "queue-operation", "content": "<task-notification><task-id>bg1</task-id></task-notification>"]))
    #expect(await inspector.refresh().tasks.live.isEmpty)
    let content = try #require(await inspector.stepContent(1))
    #expect(content.input.contains("curl"))
    #expect(!(content.input + (content.output ?? "")).contains("supersecretvalue"))
    #expect(await inspector.stepContent(0)?.input == "Look first.")

    let prompt = await inspector.prompt()
    #expect(prompt.estimated)
    #expect(prompt.sections.map(\.name) == ["/w/CLAUDE.md"])
    let context = await inspector.context()
    #expect(context.lastTokens?.totalInput == 1210)
    #expect(context.window == nil)
    #expect(context.messages.first?.role == .user)
    #expect(await inspector.entries().count == 10)
    #expect(await inspector.entryJSON(5)?.contains("supersecretvalue") == false)
}

@Test func halfLinesMalformedAppendAndTruncation() async throws {
    let file = try temp()
    try write(file, [claudeUser("one", 1)])
    try append(file, "not json\n\n{\"broken\": \n")
    let next = line(claudeUser("two", 2))
    try append(file, String(next.prefix(20)))
    let inspector = SessionInspector(file: file, agent: .claude)
    await inspector.refresh()
    #expect(await inspector.entries().map(\.type) == ["user", "malformed", "malformed"])
    try append(file, String(next.dropFirst(20)))
    await inspector.refresh()
    #expect(await inspector.trace().runs.map(\.title) == ["one", "two"])
    try write(file, [claudeUser("new", 3)])
    await inspector.refresh()
    #expect(await inspector.trace().runs.map(\.title) == ["new"])
    // A missing file is empty, not an error.
    let none = SessionInspector(file: file.appending(path: "gone"), agent: .pi)
    #expect(await none.refresh().overview.usage.isEmpty)
}

@Test func codexRollout() async throws {
    let file = try temp("rollout-2026-01-02T03-04-00-parent.jsonl")
    func item(_ type: String, _ payload: [String: Any], _ s: Int) -> [String: Any] {
        ["type": type, "timestamp": at(s), "payload": payload]
    }
    try write(file, [
        item("session_meta", ["id": "p1", "cwd": "/w", "git": ["branch": "dev"], "base_instructions": ["text": "Be Codex."]], 0),
        item("turn_context", ["model": "gpt-5.4", "effort": "high"], 1),
        item("event_msg", ["type": "user_message", "message": "go"], 1),
        item("response_item", ["type": "function_call", "name": "update_plan", "call_id": "c1",
                               "arguments": #"{"plan":[{"step":"a","status":"in_progress"}]}"#], 3),
        item("response_item", ["type": "function_call_output", "call_id": "c1", "output": "Process exited with code 1"], 4),
        item("event_msg", ["type": "token_count", "info": ["model_context_window": 200_000,
            "last_token_usage": ["input_tokens": 1000, "cached_input_tokens": 400, "output_tokens": 50]]], 5),
    ])
    try write(file.deletingLastPathComponent().appending(path: "rollout-2026-01-02T03-04-09-child.jsonl"), [
        item("session_meta", ["id": "c9", "source": ["subagent": ["thread_spawn": ["parent_thread_id": "p1", "agent_nickname": "Kid"]]]], 2),
    ])
    let inspector = SessionInspector(file: file, agent: .codex)
    let s = await inspector.refresh()
    #expect(s.conversations.map(\.name) == ["Main", "Kid"])
    #expect(s.overview.effort == "high")
    #expect(s.overview.branch == "dev")
    #expect(s.tasks.todos.map(\.text) == ["a"])
    #expect(s.overview.usage.first?.tokens == InspectTokens(input: 600, output: 50, cacheRead: 400))
    let trace = await inspector.trace()
    #expect(trace.totals.modelCalls == 1)
    #expect(trace.totals.errors == 1)
    #expect(await inspector.context().window == 200_000)
    #expect(await inspector.prompt().sections.first?.text == "Be Codex.")
}

private func piLines() -> [[String: Any]] {
    func msg(_ id: String, _ s: Int, _ m: [String: Any]) -> [String: Any] {
        ["type": "message", "id": id, "timestamp": at(s), "message": m]
    }
    return [
        ["type": "session", "id": "pi1", "cwd": "/w", "timestamp": at(0)],
        ["type": "model_change", "model": "anthropic/claude-sonnet-5-6", "timestamp": at(0)],
        msg("a", 0, ["role": "system", "content": "sys", "sections": ["preamble": "Hello"], "toolsAdded": [["name": "bash"]]]),
        msg("b", 1, ["role": "user", "content": [["type": "text", "text": "hi"]]]),
        msg("c", 2, ["role": "assistant", "model": "claude-sonnet-5-6", "durationMs": 1500, "stopReason": "toolUse",
                     "content": [["type": "toolCall", "id": "t", "name": "todo", "arguments": [:]]],
                     "usage": ["input": 1, "output": 2, "cacheRead": 3, "cacheWrite": 4, "cost": ["total": 0.5]]]),
        msg("d", 3, ["role": "toolResult", "toolCallId": "t", "toolName": "todo", "durationMs": 20,
                     "content": [["type": "text", "text": "ok"]],
                     "details": ["phases": [["name": "Fix", "tasks": [["content": "x", "status": "pending"]]]], "calls": [["name": "bash", "durationMs": 5]]]]),
    ]
}

@Test(arguments: [InspectAgent.pi, .omp]) func piAndOmpSessions(agent: InspectAgent) async throws {
    let file = try temp("2026_pi1.jsonl")
    try write(file, piLines())
    try write(file.deletingPathExtension().appending(path: "Helper.jsonl"), piLines())
    let inspector = SessionInspector(file: file, agent: agent)
    let s = await inspector.refresh()
    #expect(s.conversations.map(\.id) == ["main", "Helper"])
    #expect(s.tasks.todos.map(\.text) == ["x"] && s.tasks.todos.first?.phase == "Fix")
    #expect(s.overview.usage.first?.cost == InspectCost(usd: 1, source: .recorded))
    let trace = await inspector.trace()
    #expect(trace.runs[0].spans.map(\.depth) == [0, 0, 1])
    #expect(trace.runs[0].spans[0].duration == 1.5)
    #expect(trace.runs[0].spans[1].duration == 0.02)
    let prompt = await inspector.prompt()
    #expect(prompt.estimated == (agent == .omp))
    #expect(prompt.tools.map(\.name) == ["bash"])
    #expect(await inspector.steps(conversation: "Helper").count == 1)
}

@Test func longTextIsStillMasked() {
    let filler = String(repeating: "plain words here\n", count: 500)
    let text = filler + "password:\n  hunter2hunter2\nAuthorization: Bearer abcdefgh12345678\n" + filler + "ghp_abcdefgh12345678"
    let shown = InspectLog.shown(text)
    #expect(!shown.contains("hunter2") && !shown.contains("abcdefgh"))
    #expect(shown.hasPrefix(filler))
}

@Test(arguments: ["usage", "model_usage"]) func piUsageRecordsCount(type: String) async throws {
    let file = try temp()
    try write(file, [
        ["type": "session", "id": "pi1", "cwd": "/w", "timestamp": at(0)],
        ["type": type, "id": "u", "timestamp": at(1), "kind": "cache_warm", "provider": "anthropic", "model": "claude-sonnet-5-6",
         "usage": ["input": 1, "output": 2, "cacheRead": 3, "cacheWrite": 9, "cacheWrite1h": 4, "cost": ["total": 0.25]]],
    ])
    let s = await SessionInspector(file: file, agent: .pi).refresh()
    #expect(s.overview.usage.first?.cost == InspectCost(usd: 0.25, source: .recorded))
    #expect(s.overview.usage.first?.tokens == InspectTokens(input: 1, output: 2, cacheRead: 3, cacheWrite: 9, cacheWrite1h: 4))
}

@Test(arguments: [("Second", "Second"), ("", "Helper"), (nil, "Helper")] as [(String?, String)])
func piSessionInfoTitles(last: String?, shown: String) async throws {
    let file = try temp("2026_pi1.jsonl")
    try write(file, piLines())
    var rename: [String: Any] = ["type": "session_info", "id": "n2", "timestamp": at(5)]
    rename["name"] = last
    try write(file.deletingPathExtension().appending(path: "Helper.jsonl"),
              piLines() + [["type": "session_info", "id": "n1", "timestamp": at(4), "name": "First"], rename])
    let s = await SessionInspector(file: file, agent: .pi).refresh()
    #expect(s.conversations.map(\.name) == ["Main", shown])
}

@Test func piNestedCallsOnTheMessage() async throws {
    let file = try temp()
    try write(file, [
        ["type": "message", "id": "c", "timestamp": at(2),
         "message": ["role": "assistant", "content": [["type": "toolCall", "id": "t", "name": "exec", "arguments": [:]]]]],
        ["type": "message", "id": "d", "timestamp": at(3),
         "message": ["role": "toolResult", "toolCallId": "t", "toolName": "exec", "content": [],
                     "nestedCalls": ["complete": true,
                                     "calls": [["id": "t/1", "name": "bash", "arguments": [:], "status": "ok", "durationMs": 5]]]]],
    ])
    let inspector = SessionInspector(file: file, agent: .pi)
    await inspector.refresh()
    let spans = await inspector.trace().runs[0].spans
    #expect(spans.map(\.depth) == [0, 0, 1])
    #expect(spans.last?.duration == 0.005)
}

@Test func compactionDropsOldMessages() async throws {
    let file = try temp()
    try write(file, piLines() + [["type": "compaction", "summary": "so far", "timestamp": at(9)]])
    let inspector = SessionInspector(file: file, agent: .pi)
    await inspector.refresh()
    #expect(await inspector.context().messages.isEmpty)
    #expect(await inspector.prompt().sections.contains { $0.text == "so far" })
}

@Test func prices() {
    let t = InspectTokens(input: 1_000_000)
    #expect(InspectPrices.cost(model: "anthropic/claude-haiku-4-5-20251001", tokens: t)?.usd == 1)
    #expect(InspectPrices.cost(model: "claude-sonnet-9", tokens: t) == nil)
    // Above the long-context threshold the short rate would be a guess.
    #expect(InspectPrices.cost(model: "gpt-5.4", tokens: t) == nil)
}

@Test func largeFile() async throws {
    let file = try temp()
    let filler = String(repeating: "lorem ipsum ", count: 700)
    var block = ""
    for i in 0..<100 {
        block += line(claudeReply("m\(i)", tool("t\(i)", "Read", ["file_path": "/w/f\(i)"]), 1))
        block += line(claudeUser(result("t\(i)", filler), 2))
    }
    try Data().write(to: file)
    // About 45 MB; ids repeat between blocks, as resumed transcripts do.
    for _ in 0..<50 { try append(file, block) }
    let inspector = SessionInspector(file: file, agent: .claude)
    let start = Date()
    await inspector.refresh()
    _ = await inspector.steps()
    _ = await inspector.trace()
    _ = await inspector.context()
    #expect(Date().timeIntervalSince(start) < 20)
    #expect(await inspector.steps().count == 5000)
    let again = Date()
    await inspector.refresh()
    #expect(Date().timeIntervalSince(again) < 1)
}

// A secret lying across the 300/120 character cut must be masked before the text is cut.
@Test func secretAcrossTheCutIsMasked() async throws {
    let file = try temp()
    let url = "https://bob:S3cretPassw0rdS3cretPassw0rdS3cret@example.com/x"
    try write(file, [
        claudeUser(String(repeating: "a", count: 90) + " " + url, 1),
        claudeReply("m1", tool("t1", "Bash", ["command": "echo " + String(repeating: "b", count: 270) + " " + url]), 2),
    ])
    let inspector = SessionInspector(file: file, agent: .claude)
    await inspector.refresh()
    let step = try #require(await inspector.steps().first)
    #expect(!step.detail.contains("S3cret"), "\(step.detail.suffix(40))")
    let title = try #require(await inspector.trace().runs.first?.title)
    #expect(!title.contains("S3cret"), "\(title.suffix(40))")
}

@Test func secretFormsWithoutAKeywordReachTheMasker() {
    for text in ["sshpass -p hunter2hunter2 ssh host", "curl -u bob:hunter2hunter2 example.com"] { // fake value, gitleaks:allow
        #expect(InspectLog.mask(text) == AgentSecrets.mask(text))
    }
}

// The inspector's own copy of DataLossTests.secretsAreMasked, plus flags and headers without a keyword.
@Test(arguments: [
    "cli --token s3cretv", "cli --password s3cretv", "cli --password=s3cretv", "cli --client-secret s3cretv",
    "cli --api-key \"s3cretv two\"", "curl -u bob:s3cretv http://x", "curl --user 'bob:s3cretv two' http://x", // fake value, gitleaks:allow
    "sshpass -p s3cretv ssh h", "curl -H 'Cookie: sid=s3cretv; t=s3cretv' http://x", "Set-Cookie: sid=s3cretv; Path=/",
    "jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJzM2NyZXR2In0.s3cretvsig", "curl -H 'X-Auth: s3cretv' http://x", // fake value, gitleaks:allow
    "password = \"correct horse s3cretv battery\"", "api_key: 'two words s3cretv'",
    "tool --auth s3cretv", "curl -H 'X-Goog-Auth: s3cretv'", "curl -H 'X-Session-Id: s3cretv'",
])
func inspectorMasksSecrets(_ text: String) async throws {
    let file = try temp()
    try write(file, [claudeReply("m1", tool("t1", "Bash", ["command": text]), 1),
                     claudeUser(result("t1", text), 2)])
    let inspector = SessionInspector(file: file, agent: .claude)
    await inspector.refresh()
    let step = try #require(await inspector.steps().first)
    let content = try #require(await inspector.stepContent(step.id))
    let entry = try #require(await inspector.entryJSON(1))
    for shown in [step.detail, content.input, content.output ?? "", entry] {
        #expect(!shown.contains("s3cretv") && !shown.contains("eyJzdWIi") && !shown.contains("horse"), "\(shown)")
    }
}
