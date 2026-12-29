import Foundation

/// pi and omp session files: `<agent home>/sessions/<folder>/<timestamp>_<id>.jsonl`, one JSON object
/// per line, append-only but for omp's first `title` line, which is rewritten in place. A turn is a
/// user prompt and what follows it up to the next one; the last text of the agent is its reply.
public enum PiSession {
    /// The session id in a file's name (after the timestamp).
    public static func id(fileName name: String) -> String? {
        guard name.hasSuffix(".jsonl"), let bar = name.lastIndex(of: "_") else { return nil }
        let id = String(name[name.index(after: bar)...].dropLast(6))
        return UUID(uuidString: id) == nil ? nil : id.lowercased()
    }

    /// Streams the file (one chunk at a time), as `CodexRollout.parse` does.
    public static func parse(_ url: URL, chunkSize: Int = 1 << 20) throws -> CodexRollout.Parsed {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var out = Reader()
        var pending = Data(), bytes = 0
        while let chunk = try autoreleasepool(invoking: { try h.read(upToCount: chunkSize) }), !chunk.isEmpty {
            let old = pending.count
            pending.append(chunk)
            guard let lastNL = pending[(pending.startIndex + old)...].lastIndex(of: 0x0A) else { continue }
            let complete = pending[pending.startIndex...lastNL]
            autoreleasepool { out.read(complete, at: bytes) }
            bytes += complete.count
            pending = Data(pending[pending.index(after: lastNL)...])
        }
        return out.parsed(bytes: bytes)
    }

    /// Complete lines already in memory, starting at byte `offset` of the file.
    public static func parse(_ data: Data, at offset: Int) -> CodexRollout.Parsed {
        var out = Reader()
        out.read(data, at: offset)
        return out.parsed(bytes: offset + data.count)
    }

    private struct Reader {
        var meta = CodexRollout.Meta()
        var title: String?
        var turns: [Transcript.Turn] = []
        var first: Date?, last: Date?
        var lastTurnOffset: Int?

        func parsed(bytes: Int) -> CodexRollout.Parsed {
            .init(meta: meta, threadName: title, turns: turns, firstTimestamp: first, lastTimestamp: last,
                  bytes: bytes, lastTurnOffset: lastTurnOffset)
        }

        mutating func read(_ data: Data, at base: Int) {
            for line in data.split(separator: 0x0A) {
                autoreleasepool {
                    // Tool results are most of a file and hold nothing for the index but their time.
                    guard line.count < Transcript.outlineMaxLine,
                          let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
                    entry(o, at: base + line.startIndex - data.startIndex)
                }
            }
        }

        private mutating func entry(_ o: [String: Any], at offset: Int) {
            let stamp = o["timestamp"] as? String
            if let date = stamp.flatMap({ CodexRollout.Accumulator.iso.date(from: $0) }) {
                if first == nil { first = date }
                last = date
            }
            switch o["type"] as? String {
            case "session":
                meta.id = o["id"] as? String
                meta.cwd = o["cwd"] as? String
                name(o["title"])
            case "title", "title_change": name(o["title"])
            case "session_info": name(o["name"])
            case "message":
                guard let m = o["message"] as? [String: Any] else { return }
                let text = m["content"] as? String ?? (m["content"] as? [[String: Any]] ?? [])
                    .filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
                switch m["role"] as? String {
                // "agent": a message the agent put in the user's place (a reminder, a subagent's answer).
                case "user" where m["attribution"] as? String != "agent":
                    turns.append(.init(index: turns.count + 1, uuid: o["id"] as? String ?? "pi@\(offset)", timestamp: stamp,
                                       prompt: text, assistantText: nil, assistantUuid: nil, beforeCompaction: false, entryUuids: []))
                    lastTurnOffset = offset
                case "assistant":
                    guard let t = turns.last, !text.isEmpty else { return }
                    turns[turns.count - 1] = .init(index: t.index, uuid: t.uuid, timestamp: t.timestamp, prompt: t.prompt,
                                                   assistantText: text, assistantUuid: o["id"] as? String,
                                                   beforeCompaction: false, entryUuids: [])
                default: break
                }
            default: break
            }
        }

        private mutating func name(_ value: Any?) {
            if let s = value as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty { title = s }
        }
    }
}
