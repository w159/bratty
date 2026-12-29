import Foundation

/// One thing a session line says, the same for every agent.
enum InspectEvent {
    case prompt(String)
    /// A part of what the model is sent besides the conversation. `id` replaces an earlier one.
    case part(InspectPromptPart.Kind, id: String, text: String)
    case text(call: String?, String)
    case thought(call: String?, String)
    case toolCall(call: String?, id: String, name: String, input: Any)
    case toolResult(id: String, output: String, isError: Bool, seconds: Double?, nested: [(String, Double?)])
    case usage(call: String?, model: String?, InspectTokens, cost: Double?, seconds: Double?)
    /// The model's last word of a turn.
    case stopped
    case finishedTask(String)
    case compacted
}

struct InspectFacts {
    var sessionID, model, effort, provider, location, branch, title, version: String?
    var parentThread: String?
    var window: Int?
}

struct InspectLine {
    var type = "?"
    var role: String?
    var time: Date?
    var events: [InspectEvent] = []
}

enum InspectDecode {
    private static func dict(_ v: Any?) -> [String: Any] { v as? [String: Any] ?? [:] }
    private static func list(_ v: Any?) -> [[String: Any]] { (v as? [Any])?.compactMap { $0 as? [String: Any] } ?? [] }
    private static func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
    private static func double(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    /// A string, or the `text` of its blocks.
    static func text(_ v: Any?) -> String {
        if let s = v as? String { return s }
        return list(v).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    static func json(_ v: Any) -> String {
        if let s = v as? String { return s }
        guard JSONSerialization.isValidJSONObject(v),
              let d = try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return String(describing: v) }
        return String(decoding: d, as: UTF8.self)
    }

    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()
    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        return (try? fractional.parse(s)) ?? (try? plain.parse(s))
    }

    /// nil for a line that is not a JSON object.
    static func line(_ data: Data, agent: InspectAgent, facts: inout InspectFacts) -> InspectLine? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        var l = InspectLine(type: o["type"] as? String ?? "?", time: date(o["timestamp"]))
        switch agent {
        case .claude: claude(o, &l, &facts)
        case .codex: codex(o, &l, &facts)
        case .pi, .omp: pi(o, &l, &facts)
        }
        return l
    }

    private static func claude(_ o: [String: Any], _ l: inout InspectLine, _ f: inout InspectFacts) {
        if let s = o["sessionId"] as? String { f.sessionID = f.sessionID ?? s }
        if let s = o["cwd"] as? String { f.location = s }
        if let s = o["version"] as? String { f.version = s }
        if let s = o["gitBranch"] as? String, !s.isEmpty { f.branch = s }
        if let s = o["effort"] as? String { f.effort = s }
        let m = dict(o["message"])
        l.role = m["role"] as? String
        // A background task's end can arrive as a queued prompt instead of a user line.
        if l.type == "queue-operation" || dict(o["attachment"])["type"] as? String == "queued_command" {
            let t = o["content"] as? String ?? text(dict(o["attachment"])["prompt"])
            if t.hasPrefix("<task-notification>"), let id = t.firstMatch(of: /<task-id>([^<]+)<\/task-id>/) {
                l.events.append(.finishedTask(String(id.1)))
            }
            return
        }
        switch l.type {
        case "assistant":
            let id = m["id"] as? String
            var model = m["model"] as? String
            if model == "<synthetic>" { model = nil }
            if let model { f.model = model; f.provider = "anthropic" }
            for b in list(m["content"]) {
                switch b["type"] as? String {
                case "text": l.events.append(.text(call: id, b["text"] as? String ?? ""))
                case "thinking": l.events.append(.thought(call: id, b["thinking"] as? String ?? ""))
                case "tool_use":
                    l.events.append(.toolCall(call: id, id: b["id"] as? String ?? "", name: b["name"] as? String ?? "?", input: b["input"] ?? [:]))
                default: break
                }
            }
            let u = dict(m["usage"])
            if let model, !u.isEmpty {
                l.events.append(.usage(call: id, model: model, InspectTokens(
                    input: int(u["input_tokens"]), output: int(u["output_tokens"]),
                    cacheRead: int(u["cache_read_input_tokens"]), cacheWrite: int(u["cache_creation_input_tokens"]),
                    cacheWrite1h: int(dict(u["cache_creation"])["ephemeral_1h_input_tokens"])), cost: nil, seconds: nil))
            }
            if let stop = m["stop_reason"] as? String, stop != "tool_use" { l.events.append(.stopped) }
        case "user":
            var typed = [String]()
            var hasResult = false
            if let s = m["content"] as? String { typed = [s] }
            for b in list(m["content"]) {
                if b["type"] as? String == "tool_result" {
                    hasResult = true
                    l.events.append(.toolResult(id: b["tool_use_id"] as? String ?? "", output: text(b["content"]),
                                                isError: b["is_error"] as? Bool ?? false, seconds: nil, nested: []))
                } else if b["type"] as? String == "text" {
                    typed.append(b["text"] as? String ?? "")
                }
            }
            let t = typed.joined(separator: "\n")
            if t.isEmpty || hasResult { break }
            if o["isCompactSummary"] as? Bool == true {
                l.events += [.compacted, .part(.context, id: "compact summary", text: t)]
            } else if t.hasPrefix("<task-notification>") {
                if let m = t.firstMatch(of: /<task-id>([^<]+)<\/task-id>/) { l.events.append(.finishedTask(String(m.1))) }
            } else if o["isMeta"] as? Bool == true || t.hasPrefix("<local-command") {
                l.events.append(.part(.context, id: "meta \(o["uuid"] as? String ?? "")", text: t))
            } else {
                l.events.append(.prompt(t))
            }
        case "system":
            if o["subtype"] as? String == "compact_boundary" { l.events.append(.compacted) }
        case "attachment":
            let a = dict(o["attachment"])
            l.role = a["type"] as? String
            switch a["type"] as? String {
            case "prompt_snapshot":
                for (i, s) in (a["systemPrompt"] as? [String] ?? []).enumerated() {
                    l.events.append(.part(.system, id: "system prompt \(i + 1)", text: s))
                }
            case "instructions":
                for file in list(a["files"]) {
                    l.events.append(.part(.instructions, id: file["path"] as? String ?? "instructions", text: file["content"] as? String ?? ""))
                }
            case "nested_memory":
                l.events.append(.part(.instructions, id: a["path"] as? String ?? "memory", text: text(dict(a["content"])["content"])))
            case "skill_listing":
                l.events.append(.part(.skills, id: "skills", text: a["content"] as? String ?? ""))
            case "mcp_instructions_delta":
                let names = a["addedNames"] as? [String] ?? [], blocks = a["addedBlocks"] as? [String] ?? []
                for (name, block) in zip(names, blocks) { l.events.append(.part(.mcp, id: name, text: block)) }
            case "deferred_tools_delta":
                for name in a["addedNames"] as? [String] ?? [] { l.events.append(.part(.tool, id: name, text: "")) }
            case "output_style_instructions":
                l.events.append(.part(.context, id: "output style", text: dict(a["style"])["prompt"] as? String ?? ""))
            case "hook_additional_context":
                l.events.append(.part(.context, id: "hook \(o["uuid"] as? String ?? "")",
                                      text: (a["content"] as? [String])?.joined(separator: "\n") ?? text(a["content"])))
            default: break
            }
        default: break
        }
    }

    private static func codex(_ o: [String: Any], _ l: inout InspectLine, _ f: inout InspectFacts) {
        let p = dict(o["payload"])
        let kind = p["type"] as? String
        l.role = p["role"] as? String ?? kind
        let callID = p["call_id"] as? String ?? p["id"] as? String ?? ""
        switch l.type {
        case "session_meta":
            f.sessionID = p["id"] as? String
            f.location = p["cwd"] as? String
            f.version = p["cli_version"] as? String
            f.branch = dict(p["git"])["branch"] as? String
            f.provider = p["model_provider"] as? String ?? "openai"
            let spawn = dict(dict(dict(p["source"])["subagent"])["thread_spawn"])
            f.parentThread = spawn["parent_thread_id"] as? String ?? p["parent_thread_id"] as? String
            f.title = spawn["agent_nickname"] as? String ?? p["agent_nickname"] as? String
            let base = p["instructions"] as? String ?? dict(p["base_instructions"])["text"] as? String
            if let base { l.events.append(.part(.system, id: "base instructions", text: base)) }
            for t in list(p["dynamic_tools"]) {
                l.events.append(.part(.tool, id: t["name"] as? String ?? "tool", text: json(t)))
            }
        case "turn_context":
            if let s = p["model"] as? String { f.model = s }
            if let s = p["effort"] as? String { f.effort = s }
            if let s = p["cwd"] as? String { f.location = s }
        case "compacted":
            l.events.append(.compacted)
        case "event_msg":
            switch kind {
            case "user_message": l.events.append(.prompt(p["message"] as? String ?? ""))
            case "item_completed":
                let item = dict(p["item"])
                if item["type"] as? String == "UserMessage" { l.events.append(.prompt(text(item["content"]))) }
            case "task_started":
                if int(p["model_context_window"]) > 0 { f.window = int(p["model_context_window"]) }
            case "task_complete": l.events.append(.stopped)
            case "token_count":
                let info = dict(p["info"])
                if int(info["model_context_window"]) > 0 { f.window = int(info["model_context_window"]) }
                let u = dict(info["last_token_usage"])
                guard !u.isEmpty else { break }
                // Codex counts cached tokens inside input_tokens.
                let cached = int(u["cached_input_tokens"])
                l.events.append(.usage(call: nil, model: f.model, InspectTokens(
                    input: max(0, int(u["input_tokens"]) - cached), output: int(u["output_tokens"]), cacheRead: cached),
                    cost: nil, seconds: nil))
            default: break
            }
        case "response_item":
            switch kind {
            case "message":
                let t = text(p["content"])
                switch p["role"] as? String {
                case "assistant": l.events.append(.text(call: nil, t))
                case "developer", "system": l.events.append(.part(.system, id: "developer \(t.prefix(40))", text: t))
                default:
                    // Injected context; what the user typed comes as an event_msg.
                    if t.hasPrefix("<") || t.hasPrefix("# AGENTS.md") {
                        l.events.append(.part(.instructions, id: String(t.prefix(40)), text: t))
                    }
                }
            case "reasoning":
                let t = text(p["summary"])
                if !t.isEmpty { l.events.append(.thought(call: nil, t)) }
            case "function_call", "custom_tool_call":
                let raw = p["arguments"] as? String ?? p["input"] as? String ?? ""
                let input = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) ?? raw
                l.events.append(.toolCall(call: nil, id: callID, name: p["name"] as? String ?? "?", input: input))
            case "local_shell_call":
                l.events.append(.toolCall(call: nil, id: callID, name: "shell", input: dict(p["action"])))
            case "web_search_call":
                l.events.append(.toolCall(call: nil, id: callID, name: "web_search", input: dict(p["action"])))
                l.events.append(.toolResult(id: callID, output: "", isError: false, seconds: nil, nested: []))
            case "function_call_output", "custom_tool_call_output":
                let out = p["output"]
                let t = (out as? [String: Any]).map { text($0["content"]) } ?? text(out)
                let failed = t.firstMatch(of: /(?:Process exited with code|Exit code:|"exit_code":)\s*[1-9]/) != nil
                    || (out as? [String: Any])?["success"] as? Bool == false
                l.events.append(.toolResult(id: callID, output: t, isError: failed, seconds: nil, nested: []))
            default: break
            }
        default: break
        }
    }

    /// pi and its fork omp.
    private static func pi(_ o: [String: Any], _ l: inout InspectLine, _ f: inout InspectFacts) {
        switch l.type {
        case "session":
            f.sessionID = o["id"] as? String
            f.location = o["cwd"] as? String
            f.title = o["title"] as? String ?? f.title
        case "title": f.title = o["title"] as? String ?? f.title
        case "session_info":
            // pi's rename; an empty name takes it back.
            f.title = (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        case "model_change":
            if let id = o["modelId"] as? String { f.model = id; f.provider = o["provider"] as? String }
            if let s = o["model"] as? String {
                let parts = s.split(separator: "/", maxSplits: 1).map(String.init)
                f.model = parts.last
                if parts.count == 2 { f.provider = parts[0] }
            }
        case "thinking_level_change": f.effort = o["thinkingLevel"] as? String
        case "compaction":
            l.events += [.compacted, .part(.context, id: "compact summary", text: o["summary"] as? String ?? "")]
        case "custom_message":
            l.role = o["customType"] as? String
            l.events.append(.part(.context, id: "\(l.role ?? "custom") \(o["id"] as? String ?? "")", text: text(o["content"])))
        case "model_usage", "usage":
            l.events.append(usage(o, call: "usage \(o["id"] as? String ?? "")"))
        case "message":
            let m = dict(o["message"])
            l.role = m["role"] as? String
            switch l.role {
            case "system":
                let sections = dict(m["sections"])
                for (name, v) in sections.sorted(by: { $0.key < $1.key }) {
                    l.events.append(.part(.system, id: name, text: v as? String ?? json(v)))
                }
                if sections.isEmpty { l.events.append(.part(.system, id: "system", text: text(m["content"]))) }
                for t in list(m["toolsAdded"]) {
                    l.events.append(.part(.tool, id: t["name"] as? String ?? "tool", text: json(t)))
                }
            case "developer": l.events.append(.part(.context, id: "developer \(o["id"] as? String ?? "")", text: text(m["content"])))
            case "user":
                if m["attribution"] as? String == "agent" {
                    l.events.append(.part(.context, id: "agent \(o["id"] as? String ?? "")", text: text(m["content"])))
                } else {
                    l.events.append(.prompt(text(m["content"])))
                }
            case "assistant":
                let id = o["id"] as? String
                if let s = m["model"] as? String { f.model = s }
                if let s = m["provider"] as? String { f.provider = s }
                for b in list(m["content"]) {
                    switch b["type"] as? String {
                    case "text": l.events.append(.text(call: id, b["text"] as? String ?? ""))
                    case "thinking": l.events.append(.thought(call: id, b["thinking"] as? String ?? ""))
                    case "toolCall":
                        l.events.append(.toolCall(call: id, id: b["id"] as? String ?? "", name: b["name"] as? String ?? "?",
                                                  input: b["arguments"] ?? [:]))
                    default: break
                    }
                }
                l.events.append(usage(m, call: id))
                if let stop = m["stopReason"] as? String, stop != "toolUse" { l.events.append(.stopped) }
            case "toolResult":
                let details = dict(m["details"])
                let nested = list(details["calls"] ?? dict(m["nestedCalls"])["calls"]).map {
                    ($0["name"] as? String ?? $0["tool"] as? String ?? "call", (double($0["durationMs"]) ?? double($0["ms"])).map { $0 / 1000 })
                }
                var out = text(m["content"])
                // omp's to-do tool keeps the whole list in `details`.
                if m["toolName"] as? String == "todo", details["phases"] != nil { out = json(details) }
                l.events.append(.toolResult(id: m["toolCallId"] as? String ?? "", output: out,
                                            isError: m["isError"] as? Bool ?? false,
                                            seconds: double(m["durationMs"]).map { $0 / 1000 }, nested: nested))
            default: break
            }
        default: break
        }
    }

    private static func usage(_ m: [String: Any], call: String?) -> InspectEvent {
        let u = dict(m["usage"])
        return .usage(call: call, model: m["model"] as? String, InspectTokens(
            input: int(u["input"]), output: int(u["output"]), cacheRead: int(u["cacheRead"]), cacheWrite: int(u["cacheWrite"]),
            cacheWrite1h: int(u["cacheWrite1h"] ?? dict(u["cttl"])["ephemeral1h"])),
            cost: double(dict(u["cost"])["total"]), seconds: double(m["durationMs"] ?? m["duration"]).map { $0 / 1000 })
    }
}
