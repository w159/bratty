import Foundation

// Whether a cell of Agent Setup can be filled or emptied, said before anyone clicks. Adding is asked of
// the planners that do it, so the answer and the action cannot disagree.

extension ManagePlanner {
    /// The marketplaces an agent knows; a plugin is installed by its agent from one of them.
    public static func marketplaces(_ agent: AgentID, roots: AgentRoots) -> Set<String> {
        func names(_ file: String) -> Set<String> {
            guard let o = try? object(file) else { return [] }
            if let list = o["marketplaces"] as? [[String: Any]] { return Set(list.compactMap { $0["name"] as? String }) }
            return Set((o["marketplaces"] as? [String: Any] ?? o).keys)
        }
        switch agent {
        case .claude: return names(roots.claudeDir + "/plugins/known_marketplaces.json")
        case .omp: return names(roots.home + "/.omp/marketplaces.json").union(names(roots.home + "/.omp/plugins/marketplaces.json"))
        case .codex:
            let text = ((try? fileText(roots.codexDir + "/config.toml")) ?? nil) ?? ""
            let entries = (try? MiniTOML.read(text)) ?? []
            return Set(entries.compactMap { $0.path.count > 1 && $0.path[0] == "marketplaces" ? $0.path[1] : nil })
        case .pi: return []
        }
    }

    /// Installs a plugin another agent has, from a marketplace both know.
    public static func copyPlugin(_ item: AgentItem, to: AgentID, marketplaces: Set<String>, roots: AgentRoots,
                                  environment: [String: String]) -> SyncPlan {
        var plan = SyncPlan()
        guard let at = item.name.lastIndex(of: "@"), at != item.name.startIndex, !item.name.contains(":"), to != .pi, item.agent != .pi else {
            plan.gap(to, "\(item.name) is made for \(item.agent.rawValue) and cannot be copied.")
            return plan
        }
        let market = String(item.name[item.name.index(after: at)...])
        if market == "builtin" { plan.gap(to, "\(item.name) is part of \(item.agent.rawValue).") }
        else if !marketplaces.contains(market) {
            plan.gap(to, "does not know the marketplace \(market). Add it first: Add > Marketplaces.")
        } else { return plugin(.install, item.name, agent: to, roots: roots, environment: environment) }
        return plan
    }

    /// Why the item cannot be taken away; nil when it can.
    public static func removeProblem(_ item: AgentItem, environment: [String: String]) -> String? {
        if !can(.remove, item) { return "It is a table in \((item.path as NSString).lastPathComponent); edit the file to change it." }
        guard item.kind == .plugin else { return nil }
        if item.name.hasSuffix("@builtin") { return "It is part of \(item.agent.rawValue): it can be turned off, not removed." }
        if item.agent == .pi, !item.path.contains("/extensions/"), AgentRunner.find("pi", environment) == nil { return "pi is not installed." }
        return nil
    }
}
