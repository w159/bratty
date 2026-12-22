import Foundation

// The move of a shared library (an osprey checkout) into Bratty's own folder. The old folder is only read.

extension AgentLibrary {
    /// Copy first, links after, then the paths config files hold. Every step is put back when a later one fails.
    public static func move(from old: String, to new: String, roots: AgentRoots) -> SyncPlan {
        var move = Move(old: old, new: new, roots: roots)
        do { try move.draft() } catch {
            var plan = SyncPlan()
            plan.gap(nil, reason(error))
            return plan
        }
        return move.plan
    }
}

private struct Move {
    let old: String, new: String
    let roots: AgentRoots
    var plan = SyncPlan()
    /// The real old folder and its assets.
    private var top = "", assets = ""
    private var assetsName = "assets"

    init(old: String, new: String, roots: AgentRoots) {
        self.old = old
        self.new = new
        self.roots = roots
    }

    mutating func draft() throws {
        let fm = FileManager.default
        guard AgentLibrary.isLibrary(old) else { throw SyncError(message: "\(old) is not a library.") }
        let lib = try Contents(old)
        assetsName = lib.config["assetsDir"] as? String ?? "assets"
        top = resolve(old)
        assets = resolve(lib.assetsDir)
        let dest = resolve(new)
        guard !within(dest, top), !within(top, dest), !within(dest, assets), !within(assets, dest) else {
            throw SyncError(message: "\(new) and \(old) lie one inside the other.")
        }
        if exists(new) {
            guard let names = try? fm.contentsOfDirectory(atPath: new), names.allSatisfy({ $0 == ".DS_Store" }) else {
                throw SyncError(message: "\(new) exists and is not an empty folder.")
            }
        }
        try room()
        add(nil, .clone(from: assets, to: new + "/assets"))
        try records(lib)
        assetLinks()
        homeLinks()
        configs(lib)
    }

    private func within(_ path: String, _ folder: String) -> Bool { path == folder || path.hasPrefix(folder + "/") }

    private mutating func add(_ target: LibraryTarget?, _ kind: SyncStep.Kind) {
        plan.add(AgentID(rawValue: target?.rawValue ?? "") ?? .claude, kind)
        plan.steps[plan.steps.count - 1].who = target?.rawValue ?? "library"
        plan.steps[plan.steps.count - 1].rollback = true
    }

    private mutating func edit(_ path: String, _ old: String?, _ new: String, _ added: String) {
        guard old != new else { return }
        add(nil, .edit(path: path, old: old, new: new, added: added))
        plan.steps[plan.steps.count - 1].verb = old == nil ? "create " : "change "
    }

    /// A copy that cannot be cloned needs the space of the whole folder.
    private func room() throws {
        var at = new
        while !exists(at) && at.count > 1 { at = (at as NSString).deletingLastPathComponent }
        let url = URL(fileURLWithPath: at)
        let values = try url.resourceValues(forKeys: [.volumeSupportsFileCloningKey, .volumeAvailableCapacityKey])
        var a = stat(), b = stat()
        if values.volumeSupportsFileCloning == true, stat(assets, &a) == 0, stat(at, &b) == 0, a.st_dev == b.st_dev { return }
        var size = 0
        for case let file as URL in FileManager.default.enumerator(at: URL(fileURLWithPath: assets),
                                                                   includingPropertiesForKeys: [.fileSizeKey]) ?? .init() {
            size += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        }
        if size >= values.volumeAvailableCapacity ?? 0 { throw SyncError(message: "\(new) has no room for \(size) bytes.") }
    }

    // MARK: Text

    /// `<old>/assets/` in every way it may be written.
    private func rewrite(_ text: String) -> String {
        var from = [old + "/" + assetsName + "/", assets + "/"]
        if from[0].hasPrefix(roots.home + "/") { from.append("~" + from[0].dropFirst(roots.home.count)) }
        let to = new + "/assets/"
        var out = text
        for prefix in from {
            out = out.replacingOccurrences(of: prefix, with: to)
            out = out.replacingOccurrences(of: prefix.replacingOccurrences(of: "/", with: "\\/"),
                                           with: to.replacingOccurrences(of: "/", with: "\\/"))
        }
        return out
    }

    /// The config, registry and deployment records under Bratty's names.
    private mutating func records(_ lib: Contents) throws {
        var config = try JSONSplice(lib.configText)
        try config.set([], "assetsDir", .string("assets"))
        try config.set([], "registryFile", .string("registry/active.json"))
        let mcp = lib.config["mcpSource"] as? String ?? "assets/mcp/mcp.json"
        let inside = mcp.hasPrefix(assetsName + "/")
        try config.set([], "mcpSource", .string(inside ? "assets" + mcp.dropFirst(assetsName.count) : "assets/mcp/mcp.json"))
        var text = rewrite(try config.checked())
        if assetsName != "assets" { text = text.replacingOccurrences(of: "\"\(assetsName)/", with: "\"assets/") }
        edit(new + "/library.json", nil, text, "library config")
        edit(new + "/registry/active.json", nil, rewrite(lib.registryText), "registry")
        if !inside, let servers = lib.mcpText {
            if exists(assets + "/mcp/mcp.json") { plan.gap(nil, "\(lib.mcpPath) is not copied: assets has its own mcp.json.") }
            else { edit(new + "/assets/mcp/mcp.json", nil, rewrite(servers), "MCP servers") }
        }
        if let state = try fileText(lib.statePath) { edit(new + "/.state/deployments.json", nil, rewrite(state), "deployment records") }
        for target in LibraryTarget.allCases {
            for link in lib.extraLinks(target) where !link.source.hasPrefix(assetsName + "/") {
                plan.gap(nil, "\(target.rawValue): \(link.source) is outside \(assetsName) and is not copied.")
            }
        }
    }

    // MARK: Links

    /// Where a link leads; a link in the last component of that is not followed.
    private func lead(_ text: String, at path: String) -> String {
        let full = text.hasPrefix("/") ? text : resolve((path as NSString).deletingLastPathComponent) + "/" + text
        // Not standardizingPath: it drops /private, which resolve() keeps.
        return entryPath(full)
    }

    private func moved(_ path: String) -> String { new + "/assets" + path.dropFirst(assets.count) }

    /// Links inside assets that name the old folder would dangle once it is gone.
    private mutating func assetLinks() {
        let fm = FileManager.default
        for case let rel as String in fm.enumerator(atPath: assets) ?? .init() {
            let path = assets + "/" + rel
            guard let text = try? fm.destinationOfSymbolicLink(atPath: path) else { continue }
            let to = lead(text, at: path)
            if text.hasPrefix("/") {
                if within(to, assets) { add(nil, .relink(path: new + "/assets/" + rel, from: text, to: moved(to))) }
                else if within(to, top) { plan.gap(nil, "assets/\(rel) leads to \(to), which is not copied.") }
            } else if !within(to, assets) {
                plan.gap(nil, "assets/\(rel) is a relative link that leads out of assets; check it in the copy.")
            }
        }
    }

    private mutating func homeLinks() {
        let fm = FileManager.default
        var seen: Set<String> = []
        func visit(_ path: String, _ target: LibraryTarget?, _ depth: Int) {
            guard seen.insert(path).inserted else { return }
            if let text = try? fm.destinationOfSymbolicLink(atPath: path) {
                let to = lead(text, at: path)
                if within(to, assets) {
                    if exists(to) { add(target, .relink(path: path, from: text, to: moved(to))) }
                    else { plan.gap(nil, "\(path) is left: \(to) does not exist.") }
                } else if within(to, top) {
                    plan.gap(nil, "\(path) is left: \(to) is outside assets and is not copied.")
                }
                return
            }
            // Backups of agent homes hold links this deep.
            guard depth < 7 else { return }
            for name in ((try? fm.contentsOfDirectory(atPath: path)) ?? []).sorted() {
                let child = path + "/" + name
                if (name == "projects" || name == "sessions") && !isLink(child) { continue }
                visit(child, target, depth + 1)
            }
        }
        for target in LibraryTarget.allCases { visit(TargetSpec(target, roots).home, target, 0) }
        visit(roots.home + "/.agents", nil, 0)
    }

    // MARK: Config files

    private mutating func configs(_ lib: Contents) {
        var files = [roots.codexDir + "/config.toml", roots.claudeDir + "/settings.json", lib.mcpPath]
        files += LibraryTarget.allCases.flatMap { TargetSpec($0, roots).mcpFiles }
        var seen: Set<String> = []
        for file in files {
            var path = file
            let real = resolve(file)
            guard seen.insert(real).inserted else { continue }
            do {
                guard let text = try fileText(real) else { continue }
                let new: String
                if file == roots.claudeJSON {
                    // Only user servers: `projects` and `githubRepoPaths` name the old folder as a project.
                    var json = try JSONSplice(text)
                    guard let servers = try json.raw([], "mcpServers") else { continue }
                    try json.set([], "mcpServers", .raw(rewrite(servers)))
                    new = try json.checked()
                } else if file.hasSuffix(".toml") {
                    new = text.components(separatedBy: "\n")
                        .map { $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") ? $0 : rewrite($0) }
                        .joined(separator: "\n")
                } else {
                    new = rewrite(text)
                }
                guard new != text else { continue }
                if within(real, assets) { path = moved(real) }
                else if within(real, top) {
                    plan.gap(nil, "\(file) lies in the old folder and is not changed.")
                    continue
                }
                edit(path, text, new, "paths into the new library")
            } catch {
                plan.gap(nil, "\(file) is not changed: \(reason(error))")
            }
        }
    }
}
