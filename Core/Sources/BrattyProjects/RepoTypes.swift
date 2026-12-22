import Foundation

public struct RepoCommit: Sendable, Codable, Equatable {
    public var hash, subject, author: String
    public var date: Date

    public init(hash: String, subject: String, author: String, date: Date) {
        self.hash = hash
        self.subject = subject
        self.author = author
        self.date = date
    }
}

public struct RepoStatus: Sendable, Codable, Identifiable, Equatable {
    public var id: String { path }
    public var path, name: String
    /// The folder below the scanned root, "" at the top.
    public var group: String
    /// Nil when detached.
    public var branch: String?
    public var upstream: String?
    public var ahead, behind: Int
    public var staged, modified, untracked, conflicts, stashes: Int
    public var lastCommit: RepoCommit?
    /// Credentials stripped.
    public var remoteURL: String?
    public var webURL: URL?
    public var lastFetched: Date?
    public var error: String?

    public var changeCount: Int { staged + modified + untracked + conflicts }
    public var isClean: Bool { error == nil && changeCount == 0 }

    public init(path: String, name: String, group: String = "", branch: String? = nil, upstream: String? = nil,
                ahead: Int = 0, behind: Int = 0, staged: Int = 0, modified: Int = 0, untracked: Int = 0,
                conflicts: Int = 0, stashes: Int = 0, lastCommit: RepoCommit? = nil, remoteURL: String? = nil,
                webURL: URL? = nil, lastFetched: Date? = nil, error: String? = nil) {
        self.path = path
        self.name = name
        self.group = group
        self.branch = branch
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
        self.staged = staged
        self.modified = modified
        self.untracked = untracked
        self.conflicts = conflicts
        self.stashes = stashes
        self.lastCommit = lastCommit
        self.remoteURL = remoteURL
        self.webURL = webURL
        self.lastFetched = lastFetched
        self.error = error
    }
}

public struct FileChange: Sendable, Codable, Identifiable, Hashable {
    public enum Kind: String, Sendable, Codable {
        case added, modified, deleted, renamed, untracked, conflicted
    }

    /// One file can be listed twice: staged, and changed again since.
    public var id: String { "\(staged ? "staged" : "work"):\(path)" }
    public var path: String
    public var kind: Kind
    public var staged: Bool
    /// The name before a rename.
    public var oldPath: String?

    public init(path: String, kind: Kind, staged: Bool, oldPath: String? = nil) {
        self.path = path
        self.kind = kind
        self.staged = staged
        self.oldPath = oldPath
    }
}

/// Git's own last lines, credentials masked.
public struct GitError: Error, LocalizedError, Sendable, Equatable {
    public let message: String
    public var errorDescription: String? { message }

    public init(message: String) { self.message = message }
}

enum RemoteURL {
    /// http(s) loses the whole user part (tokens often sit there as the user name); other schemes
    /// only the password, so `ssh://git@host` stays usable.
    static func strip(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)(https?://)[^/\s'"]*@"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"([A-Za-z][A-Za-z0-9+.-]*://[^/:\s'"@]+):[^/\s'"]*@"#,
                                  with: "$1@", options: .regularExpression)
    }

    static func web(_ remote: String) -> URL? {
        var host: String, path: String
        if remote.contains("://") {
            guard let c = URLComponents(string: remote), let h = c.host,
                  ["http", "https", "ssh", "git", "git+ssh"].contains(c.scheme?.lowercased() ?? "") else { return nil }
            host = h
            path = c.path
            if c.scheme?.lowercased().hasPrefix("http") == true, let port = c.port { host += ":\(port)" }
        } else {
            // scp form: [user@]host:path. A slash before the colon means a local path.
            guard let colon = remote.firstIndex(of: ":"), !remote[..<colon].contains("/") else { return nil }
            host = String(remote[..<colon].split(separator: "@").last ?? "")
            path = String(remote[remote.index(after: colon)...])
        }
        var parts = path.split(separator: "/").map(String.init)
        // An ssh config alias has no dot and no web page.
        guard host.contains("."), !parts.isEmpty else { return nil }
        if host == "ssh.dev.azure.com" || host == "vs-ssh.visualstudio.com" {
            guard parts.count == 4, parts[0] == "v3" else { return nil }
            host = "dev.azure.com"
            parts = [parts[1], parts[2], "_git", parts[3]]
        }
        if let last = parts.last, last.hasSuffix(".git") { parts[parts.count - 1] = String(last.dropLast(4)) }
        var c = URLComponents()
        c.scheme = "https"
        let hostPort = host.split(separator: ":")
        c.host = String(hostPort[0])
        if hostPort.count == 2 { c.port = Int(hostPort[1]) }
        c.path = "/" + parts.joined(separator: "/")
        return c.url
    }
}
