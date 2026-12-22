import Darwin
import Foundation

/// The host names in an OpenSSH client config, for "New SSH Host". Only `Host` names and
/// `Include` paths are read; no other value leaves this file. It lives in this target because it
/// is the Core's dependency-free one.
public enum SSHConfigHosts {
    private static let maxFiles = 256
    private static let maxBytes = 1 << 20

    /// Safe to hand to `ssh` as a destination: not empty, not an option, nothing invisible.
    public static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, !host.hasPrefix("-") else { return false }
        return host.unicodeScalars.allSatisfy {
            switch $0.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }
    }

    /// The names of `home`/.ssh/config and what it includes, in file order, once each. Patterns
    /// (`*`, `?`, `!`) are skipped. Relative includes are under `home`/.ssh, as in ssh.
    public static func hosts(home: URL, maxDepth: Int = 16) -> [String] {
        let ssh = home.appendingPathComponent(".ssh", isDirectory: true)
        var names: [String] = []
        var seen = Set<String>()
        var visited = Set<String>()

        func read(_ path: String, depth: Int) {
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            // Each file once: an include cycle ends here. Regular files only (a FIFO would block).
            var info = stat()
            guard depth <= maxDepth, visited.count < maxFiles, visited.insert(real).inserted,
                  stat(real, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= maxBytes,
                  let data = FileManager.default.contents(atPath: real) else { return }
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                var words = words(line)
                guard !words.isEmpty else { continue }
                switch words.removeFirst().lowercased() {
                case "host":
                    for name in words where !name.contains(where: { "*?!".contains($0) }) && isValidHost(name) {
                        if seen.insert(name).inserted { names.append(name) }
                    }
                case "include":
                    for pattern in words {
                        let full = pattern.hasPrefix("~/") ? home.path + pattern.dropFirst()
                            : pattern.hasPrefix("/") ? pattern : ssh.path + "/" + pattern
                        for file in matches(full) { read(file, depth: depth + 1) }
                    }
                default:
                    break
                }
            }
        }
        read(ssh.appendingPathComponent("config").path, depth: 0)
        return names
    }

    /// A config line as words: split at blanks (and the `=` after the keyword), "quoted" parts
    /// kept whole, a `#` word ends the line.
    private static func words(_ line: Substring) -> [String] {
        var out: [String] = [], word = "", quoted = false
        for c in line {
            if c == "\"" {
                quoted.toggle()
            } else if !quoted && (c == " " || c == "\t" || (c == "=" && out.count + (word.isEmpty ? 0 : 1) == 1)) {
                if !word.isEmpty { out.append(word); word = "" }
            } else if !quoted && c == "#" && word.isEmpty {
                break
            } else {
                word.append(c)
            }
        }
        if !word.isEmpty { out.append(word) }
        return out
    }

    private static func matches(_ pattern: String) -> [String] {
        var g = glob_t()
        defer { globfree(&g) }
        guard glob(pattern, 0, nil, &g) == 0 else { return [] }
        return (0..<Int(g.gl_pathc)).compactMap { g.gl_pathv[$0].map { String(cString: $0) } }
    }
}
