import Foundation

// Parsing of `tmux list-panes -a` and `show-environment`. Session names, window names, titles and
// commands are untrusted text: fields are split on a random separator a program in a pane cannot know,
// control and format characters are stripped, and tmux is only ever addressed by `$id` / `%id`.

public struct TmuxPaneInfo: Equatable, Sendable {
    public var serverPID: Int32
    public var session: String   // "$3"
    public var window: String    // "@4"
    public var pane: String      // "%5"
    public var dead: Bool
    public var exitStatus: Int?
    public var activity: Date
    public var attached: Int
    public var active: Bool      // the active pane of the session's current window
    public var command: String
    public var sessionName: String
    public var windowName: String
    public var title: String
}

/// Who created a session: an Bratty pane (`probably`: read from the server's environment, not the session's).
public struct TmuxOwner: Equatable, Sendable {
    public var paneID: String?
    public var probably = false
    public init(paneID: String? = nil, probably: Bool = false) {
        self.paneID = paneID
        self.probably = probably
    }
}

public enum TmuxStatus {
    public static let fields = ["pid", "session_id", "window_id", "pane_id", "pane_dead", "pane_dead_status", "window_activity",
                         "session_attached", "window_active", "pane_active", "pane_current_command", "session_name",
                         "window_name", "pane_title"]

    public static func makeSeparator() -> String { "|:\(UUID().uuidString.prefix(12)):|" }

    /// The `-F` argument. Every record starts with the separator.
    public static func format(separator: String) -> String { fields.map { separator + "#{\($0)}" }.joined() }

    public static func parse(_ output: String, separator: String) -> [TmuxPaneInfo] {
        output.split(separator: "\n").compactMap { line in
            let p = line.components(separatedBy: separator)
            guard p.count == fields.count + 1, p[0].isEmpty else { return nil }
            let f = Array(p.dropFirst())
            guard let pid = Int32(f[0]), isID(f[1], "$"), isID(f[2], "@"), isID(f[3], "%") else { return nil }
            return TmuxPaneInfo(serverPID: pid, session: f[1], window: f[2], pane: f[3], dead: f[4] == "1",
                                exitStatus: Int(f[5]), activity: Date(timeIntervalSince1970: Double(f[6]) ?? 0),
                                attached: Int(f[7]) ?? 0, active: f[8] == "1" && f[9] == "1",
                                command: clean(f[10]), sessionName: clean(f[11]), windowName: clean(f[12]),
                                title: clean(f[13]))
        }
    }

    public static func isID(_ s: String, _ prefix: Character) -> Bool {
        s.first == prefix && s.count > 1 && s.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// No control or format characters (escapes, bidi overrides), at most `limit` characters.
    public static func clean(_ s: String, limit: Int = 80) -> String {
        let kept = s.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return false
            default: return true
            }
        }
        return String(String(String.UnicodeScalarView(kept)).prefix(limit))
    }

    /// `show-environment ... BRATTY_PANE_ID` output. "BRATTY_PANE_ID=x": that pane. "-BRATTY_PANE_ID": tmux saw a
    /// creator without it (outside Bratty). Nil: not recorded ("unknown variable").
    public static func paneID(environment output: String) -> String?? {
        for line in output.split(separator: "\n") {
            if line == "-BRATTY_PANE_ID" { return .some(nil) }
            if line.hasPrefix("BRATTY_PANE_ID=") {
                let v = clean(String(line.dropFirst("BRATTY_PANE_ID=".count)))
                return .some(v.isEmpty ? nil : v)
            }
        }
        return nil
    }

    /// The server is gone or the socket is stale (not: any other failure, such as a timeout).
    public static func isNoServer(_ output: String) -> Bool {
        output.contains("no server running") || output.contains("error connecting to") || output.contains("no sessions")
    }
}
