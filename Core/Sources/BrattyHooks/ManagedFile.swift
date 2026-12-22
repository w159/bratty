import Foundation
import BrattyPrivateFile

/// A whole file Bratty puts into an agent's config folder (the Bratty skill, pi's extension):
/// plan, show, apply. A file without Bratty's marker line is the user's: never written, never removed.
/// Nothing under an osprey checkout is written or removed either.
public enum ManagedFile {
    public enum Item: String, CaseIterable, Sendable {
        case claudeSkill, sharedSkill, piExtension

        /// The whole line that says Bratty wrote the file.
        public var marker: String { self == .piExtension ? "// bratty-managed" : "<!-- bratty-managed -->" }

        /// lmux's marker line: a file carrying it is ours too.
        var legacyMarker: String { marker.replacingOccurrences(of: "bratty", with: "lmux") }

        /// Where lmux put this file.
        public func legacyDestination(environment env: [String: String] = ProcessInfo.processInfo.environment) -> String {
            root(environment: env) + (self == .piExtension ? "/agent/extensions/lmux.ts" : "/skills/lmux/SKILL.md")
        }

        /// The file in Bratty's bundled `agents` resources.
        public var resource: String { self == .piExtension ? "pi/bratty.ts" : "skills/bratty/SKILL.md" }

        /// The agent's config folder: `$CLAUDE_CONFIG_DIR` or `~/.claude`, `~/.agents`, `~/.pi`.
        public func root(environment env: [String: String] = ProcessInfo.processInfo.environment) -> String {
            let home = env["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
            switch self {
            case .claudeSkill:
                let dir = env["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.claude"
                return URL(fileURLWithPath: dir, isDirectory: true).path
            case .sharedSkill: return home + "/.agents"
            case .piExtension: return home + "/.pi"
            }
        }

        public func destination(environment env: [String: String] = ProcessInfo.processInfo.environment) -> String {
            root(environment: env) + (self == .piExtension ? "/agent/extensions/bratty.ts" : "/skills/bratty/SKILL.md")
        }
    }

    public struct Plan: Sendable, Equatable {
        public var item: Item
        public var path: String
        /// Where `path` really is (symlinks followed): what gets written.
        public var realPath: String
        /// `realPath` left the agent's config folder through a symlink: confirm with the real path.
        public var outsideRoot: Bool
        public var before: String?
        /// nil: remove the file.
        public var after: String?
        /// lmux's copy, which applying the plan removes; nil: none that is ours.
        public var legacy: String? = nil
        var legacyBefore: String? = nil
        public var changed: Bool { before != after || legacy != nil }
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case foreign(String)
        case outsideConfig(String)
        case changedSincePlanned(String)
        case unmarkedContent
        case osprey(String)

        public var description: String {
            switch self {
            case .foreign(let p): return "\(p) wasn’t written by Bratty; it was left as it is."
            case .outsideConfig(let p): return "\(p) is outside the agent’s config folder; nothing was written."
            case .changedSincePlanned(let p): return "\(p) changed since it was shown; nothing was written."
            case .unmarkedContent: return "Bratty’s bundled file has no bratty-managed line."
            case .osprey(let p): return "\(p) is managed by osprey, change it there."
            }
        }
    }

    public static func isManaged(_ text: String, _ item: Item) -> Bool {
        text.split(whereSeparator: \.isNewline).contains {
            let line = $0.trimmingCharacters(in: .whitespaces)
            return line == item.marker || line == item.legacyMarker
        }
    }

    public static func planInstall(_ item: Item, content: String,
                                   environment env: [String: String] = ProcessInfo.processInfo.environment) throws -> Plan {
        guard isManaged(content, item) else { throw Failure.unmarkedContent }
        var p = try plan(item, environment: env)
        try refuseOsprey(p.realPath)
        if let before = p.before, !isManaged(before, item) { throw Failure.foreign(p.path) }
        p.after = content
        findLegacy(&p, environment: env)
        return p
    }

    /// Nothing to remove: an unchanged plan.
    public static func planUninstall(_ item: Item,
                                     environment env: [String: String] = ProcessInfo.processInfo.environment) throws -> Plan {
        var p = try plan(item, environment: env)
        try refuseOsprey(p.realPath)
        findLegacy(&p, environment: env)
        guard let before = p.before else { return p }
        // Bratty never makes links: a linked file is the user's arrangement (a checkout, a dotfiles repo).
        guard isManaged(before, item), !isLink(p.path) else { throw Failure.foreign(p.path) }
        p.after = nil
        return p
    }

    /// `allowOutside`: the user confirmed the real path.
    public static func apply(_ p: Plan, allowOutside: Bool = false) throws {
        guard p.changed else { return }
        guard !p.outsideRoot || allowOutside else { throw Failure.outsideConfig(p.realPath) }
        guard resolve(p.path) == p.realPath, try HookInstaller.read(p.realPath) == p.before else {
            throw Failure.changedSincePlanned(p.path)
        }
        try refuseOsprey(p.realPath)
        let fm = FileManager.default
        let url = URL(fileURLWithPath: p.realPath)
        if p.before != p.after {
            if let after = p.after {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try PrivateFile.replace(url, Data(after.utf8), mode: PrivateFile.mode(of: url.path) ?? 0o644)
            } else {
                try remove(p.path, at: url, of: p.item)
            }
        }
        if let old = p.legacy, try HookInstaller.read(old) == p.legacyBefore {
            try remove(old, at: URL(fileURLWithPath: old), of: p.item)
        }
    }

    /// Removes the file; a skill's own folder goes too when that file was all it had.
    private static func remove(_ path: String, at url: URL, of item: Item) throws {
        let fm = FileManager.default
        try fm.removeItem(at: url)
        let dir = (path as NSString).deletingLastPathComponent
        if item != .piExtension, !isLink(dir), (try? fm.contentsOfDirectory(atPath: dir))?.isEmpty == true {
            try? fm.removeItem(atPath: dir)
        }
    }

    /// lmux's file, when it carries the marker and is a plain file in a plain folder.
    private static func findLegacy(_ p: inout Plan, environment env: [String: String]) {
        let old = p.item.legacyDestination(environment: env)
        guard !isLink(old), !isLink((old as NSString).deletingLastPathComponent),
              (try? refuseOsprey(resolve(old))) != nil,
              let text = (try? HookInstaller.read(old)) ?? nil, isManaged(text, p.item) else { return }
        p.legacy = old
        p.legacyBefore = text
    }

    private static func plan(_ item: Item, environment env: [String: String]) throws -> Plan {
        let root = item.root(environment: env), path = item.destination(environment: env)
        let real = resolve(path)
        // The config folder itself may be the link: compare against where its parent really is.
        let expected = resolve((root as NSString).deletingLastPathComponent) + "/" + (root as NSString).lastPathComponent
        let before = try HookInstaller.read(real)
        return Plan(item: item, path: path, realPath: real, outsideRoot: !real.hasPrefix(expected + "/"),
                    before: before, after: before)
    }

    /// A folder above `realPath` holds osprey.json: osprey writes there, Bratty does not.
    private static func refuseOsprey(_ realPath: String) throws {
        var dir = realPath
        while dir.count > 1 {
            dir = (dir as NSString).deletingLastPathComponent
            if FileManager.default.fileExists(atPath: dir + "/osprey.json") { throw Failure.osprey(realPath) }
        }
    }

    static func isLink(_ path: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
    }

    /// Follows every symlink in `path`, also dangling ones and under folders not made yet.
    static func resolve(_ path: String) -> String {
        var rest = path.split(separator: "/").map(String.init)
        var out = "", hops = 0
        while !rest.isEmpty {
            let c = rest.removeFirst()
            if c == "." { continue }
            if c == ".." {
                out = (out as NSString).deletingLastPathComponent
                if out == "/" { out = "" }
                continue
            }
            let next = out + "/" + c
            if hops < 40, let d = try? FileManager.default.destinationOfSymbolicLink(atPath: next) {
                hops += 1
                if d.hasPrefix("/") { out = "" }
                rest = d.split(separator: "/").map(String.init) + rest
                continue
            }
            out = next
        }
        return out.isEmpty ? "/" : out
    }
}
