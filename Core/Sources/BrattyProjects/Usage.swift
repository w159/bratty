import BrattyPrivateFile
import Darwin
import Foundation

public struct UsageDay: Sendable, Codable, Hashable {
    /// yyyy-MM-dd, local.
    public var day: String
    /// "claude" or "codex".
    public var agent: String
    public var cwd: String
    public var model: String
    public var input, output, cacheRead, cacheWrite: Int
    public var turns: Int
    public var sessions: Set<String>

    /// Cache reads are kept apart.
    var tokens: Int { input + output + cacheWrite }

    public init(day: String, agent: String, cwd: String, model: String, input: Int = 0, output: Int = 0,
                cacheRead: Int = 0, cacheWrite: Int = 0, turns: Int = 0, sessions: Set<String> = []) {
        self.day = day
        self.agent = agent
        self.cwd = cwd
        self.model = model
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.turns = turns
        self.sessions = sessions
    }
}

public struct UsageReport: Sendable, Codable {
    public var days: [UsageDay]

    public init(days: [UsageDay] = []) { self.days = days }

    /// Zero-filled, oldest first.
    public func tokensByDay(last n: Int, now: Date) -> [(day: Date, tokens: Int)] {
        let calendar = Calendar(identifier: .gregorian)
        let today = calendar.startOfDay(for: now)
        let sums = days.reduce(into: [String: Int]()) { $0[$1.day, default: 0] += $1.tokens }
        return (0..<max(0, n)).reversed().compactMap { back in
            calendar.date(byAdding: .day, value: -back, to: today).map { ($0, sums[Self.day($0)] ?? 0) }
        }
    }

    /// From the whole day `date` falls on.
    public func totals(since date: Date) -> (tokens: Int, output: Int, turns: Int, sessions: Int) {
        let recent = since(date)
        return (recent.reduce(0) { $0 + $1.tokens }, recent.reduce(0) { $0 + $1.output },
                recent.reduce(0) { $0 + $1.turns }, recent.reduce(into: Set<String>()) { $0.formUnion($1.sessions) }.count)
    }

    public func byModel(since date: Date) -> [(model: String, tokens: Int)] {
        since(date).reduce(into: [String: Int]()) { $0[$1.model, default: 0] += $1.tokens }
            .filter { $0.value > 0 }
            .sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            .map { ($0.key, $0.value) }
    }

    /// Usage whose working folder is at or below the repository.
    public func forRepo(_ path: String) -> UsageReport {
        let path = (path as NSString).standardizingPath
        return UsageReport(days: days.filter { $0.cwd == path || $0.cwd.hasPrefix(path + "/") })
    }

    private func since(_ date: Date) -> [UsageDay] {
        let first = Self.day(date)
        return days.filter { $0.day >= first }
    }

    static func day(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// Token use from Claude Code transcripts and Codex rollouts, cached per file by size and mtime.
public enum UsageReader {
    private struct Entry: Codable {
        var size: Int
        var mtime: Double
        var days: [UsageDay]
    }

    public static func scan(claudeProjects: URL, codexHome: URL, days: Int = 30, cache: URL) -> UsageReport {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        let old = (try? Data(contentsOf: cache)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        var new: [String: Entry] = [:]
        // ponytail: compressed rollouts (.jsonl.zst) are skipped, the system has no zstd decoder;
        // Codex only compresses old ones. Add a decoder if older history must show.
        let roots = [(claudeProjects, "claude"), (codexHome.appendingPathComponent("sessions"), "codex"),
                     (codexHome.appendingPathComponent("archived_sessions"), "codex")]
        for (root, agent) in roots {
            guard let files = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { continue }
            for case let file as URL in files where file.pathExtension == "jsonl" {
                guard let v = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                      let size = v.fileSize, let mtime = v.contentModificationDate, mtime >= cutoff else { continue }
                if let hit = old[file.path], hit.size == size, hit.mtime == mtime.timeIntervalSince1970 {
                    new[file.path] = hit
                } else if let data = try? Data(contentsOf: file, options: .alwaysMapped) {
                    var parser = Parser(agent: agent, session: file.deletingPathExtension().lastPathComponent)
                    parser.read(data)
                    new[file.path] = Entry(size: size, mtime: mtime.timeIntervalSince1970, days: parser.finish())
                }
            }
        }
        if let data = try? JSONEncoder().encode(new) {
            try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? PrivateFile.replace(cache, data, mode: 0o600)
        }
        var sum = Sum()
        let first = UsageReport.day(cutoff)
        for entry in new.values { for d in entry.days where d.day >= first { sum.add(d) } }
        return UsageReport(days: sum.days.values.sorted {
            ($0.day, $0.agent, $0.cwd, $0.model) < ($1.day, $1.agent, $1.cwd, $1.model)
        })
    }

    private struct Sum {
        var days: [[String]: UsageDay] = [:]

        mutating func add(_ d: UsageDay) {
            let key = [d.day, d.agent, d.cwd, d.model]
            guard var have = days[key] else { days[key] = d; return }
            have.input += d.input
            have.output += d.output
            have.cacheRead += d.cacheRead
            have.cacheWrite += d.cacheWrite
            have.turns += d.turns
            have.sessions.formUnion(d.sessions)
            days[key] = have
        }
    }

    private struct Parser {
        let agent: String
        var session: String
        var cwd = ""
        var model = ""
        var sum = Sum()
        /// Claude repeats a message over several lines: the last one counts.
        var messages: [String: UsageDay] = [:]
        /// Prompts wait for the reply that names their model.
        var prompts: [UsageDay] = []
        var codexTotal: Int?
        private let iso = ISO8601DateFormatter.fractional
        private let plain = ISO8601DateFormatter()

        init(agent: String, session: String) {
            self.agent = agent
            self.session = session
        }

        /// Only lines with a telling byte pattern are parsed: most are big tool output.
        mutating func read(_ data: Data) {
            let codex = agent == "codex"
            let wanted = (codex ? [#""token_count""#, #""session_meta""#, #""turn_context""#, #""user_message""#]
                                : [#""usage""#, #""type":"user""#]).map { Array($0.utf8) }
            let toolResult = Array(#""type":"tool_result""#.utf8)
            data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
                guard let base = buffer.baseAddress else { return }
                var start = 0
                while start < buffer.count {
                    let end = memchr(base + start, 0x0a, buffer.count - start)
                        .map { UnsafeRawPointer($0) - base } ?? buffer.count
                    let line = base + start, length = end - start
                    start = end + 1
                    func has(_ needle: [UInt8]) -> Bool { memmem(line, length, needle, needle.count) != nil }
                    guard let hit = wanted.firstIndex(where: has), codex || hit == 0 || !has(toolResult) else { continue }
                    autoreleasepool {
                        let bytes = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: line), count: length,
                                         deallocator: .none)
                        guard let o = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return }
                        if codex { self.codex(o) } else { self.claude(o) }
                    }
                }
            }
        }

        private func row(_ o: [String: Any]) -> UsageDay? {
            guard let text = o["timestamp"] as? String,
                  let date = iso.date(from: text) ?? plain.date(from: text) else { return nil }
            return UsageDay(day: UsageReport.day(date), agent: agent, cwd: cwd, model: model, sessions: [session])
        }

        private mutating func claude(_ o: [String: Any]) {
            guard let message = o["message"] as? [String: Any] else { return }
            cwd = o["cwd"] as? String ?? cwd
            session = o["sessionId"] as? String ?? session
            switch o["type"] as? String {
            case "assistant":
                guard let usage = message["usage"] as? [String: Any],
                      let id = message["id"] as? String ?? o["uuid"] as? String else { return }
                let name = message["model"] as? String ?? ""
                if name != "<synthetic>" { model = name }
                guard var d = row(o) else { return }
                d.input = usage["input_tokens"] as? Int ?? 0
                d.output = usage["output_tokens"] as? Int ?? 0
                d.cacheRead = usage["cache_read_input_tokens"] as? Int ?? 0
                d.cacheWrite = usage["cache_creation_input_tokens"] as? Int ?? 0
                guard d.tokens + d.cacheRead > 0 else { return }
                messages[id] = d
                flushPrompts()
            case "user":
                if o["isMeta"] as? Bool == true || o["isSidechain"] as? Bool == true
                    || o["isCompactSummary"] as? Bool == true { return }
                if let parts = message["content"] as? [[String: Any]],
                   parts.contains(where: { $0["type"] as? String == "tool_result" }) { return }
                prompt(o)
            default:
                break
            }
        }

        private mutating func codex(_ o: [String: Any]) {
            guard let p = o["payload"] as? [String: Any] else { return }
            switch (o["type"] as? String, p["type"] as? String) {
            case ("session_meta", _):
                session = p["id"] as? String ?? session
                cwd = p["cwd"] as? String ?? cwd
            case ("turn_context", _):
                cwd = p["cwd"] as? String ?? cwd
                model = p["model"] as? String ?? model
                flushPrompts()
            case ("event_msg", "user_message"):
                prompt(o)
            case ("event_msg", "token_count"):
                guard let info = p["info"] as? [String: Any],
                      let last = info["last_token_usage"] as? [String: Any], var d = row(o) else { return }
                // The same count is reported again when only the rate limits changed.
                let total = (info["total_token_usage"] as? [String: Any])?["total_tokens"] as? Int
                if let total, total == codexTotal { return }
                codexTotal = total
                // Codex's input includes what came from the cache.
                d.cacheRead = last["cached_input_tokens"] as? Int ?? 0
                d.input = max(0, (last["input_tokens"] as? Int ?? 0) - d.cacheRead)
                d.output = last["output_tokens"] as? Int ?? 0
                sum.add(d)
            default:
                break
            }
        }

        private mutating func prompt(_ o: [String: Any]) {
            guard var d = row(o) else { return }
            d.turns = 1
            prompts.append(d)
            if agent == "codex", !model.isEmpty { flushPrompts() }
        }

        private mutating func flushPrompts() {
            for var d in prompts {
                d.model = model
                sum.add(d)
            }
            prompts = []
        }

        mutating func finish() -> [UsageDay] {
            flushPrompts()
            for d in messages.values { sum.add(d) }
            return Array(sum.days.values)
        }
    }
}

private extension ISO8601DateFormatter {
    static var fractional: ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }
}
