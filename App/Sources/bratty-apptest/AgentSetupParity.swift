import BrattyAgents
import Foundation
@testable import BrattyUI

/// Every cell of Agent Setup against what a click on it would do. A cell that shows an item can take it
/// away, one that shows nothing can add it, or the cell says beforehand why not, and then it is really
/// so. Plans only: nothing runs. The result is what disagrees.
@MainActor
func agentSetupDisagreements(_ m: AgentSetupModel) -> [String] {
    var out: [String] = []
    m.agentFilter = nil
    m.search = ""
    for tab in [SetupTab.skill, .agent, .hook, .mcp, .plugin] {
        m.tab = tab
        for row in m.rows {
            for agent in AgentID.allCases {
                let shown = row.marks[agent.rawValue]
                m.pending = nil
                m.failure = nil
                let reason = row.reason(agent)
                if row.items(agent).isEmpty {
                    if reason != nil {
                        // Borrowed: it is there already, whatever could be put beside it.
                        if shown == .borrowed { continue }
                        let plan = SetupAdder(roots: m.roots, environment: m.environment).plan(Array(row.items.prefix(1)), to: agent)
                        if !plan.steps.isEmpty { out.append("\(tab.rawValue) | \(agent.rawValue) | says no, can add | \(row.name) | \(reason ?? "")") }
                        if shown != .blocked { out.append("\(tab.rawValue) | \(agent.rawValue) | reason not shown | \(row.name) | \(reason ?? "")") }
                        continue
                    }
                    m.copy([row], to: agent)
                } else {
                    m.agentFilter = agent
                    m.askRemove([row])
                    m.agentFilter = nil
                }
                let works = m.pending?.canApply == true
                let why = (m.pending?.gaps.first ?? m.pending?.notes.first ?? m.failure ?? "no reason").prefix(150)
                if works == (reason != nil) { out.append("\(tab.rawValue) | \(agent.rawValue) | \(row.items(agent).isEmpty ? "add" : "remove") | \(row.name) | \(why)") }
            }
        }
    }
    m.pending = nil
    m.failure = nil
    return out
}

/// `--agent-setup-parity HOME`: the same over a copy of a real home (never the real one).
@MainActor
func runAgentSetupParity(_ home: String) async -> Int32 {
    let m = AgentSetupModel(environment: ["HOME": home, "PATH": "/usr/bin:/bin"])
    let start = Date()
    await m.load()
    print(String(format: "read in %.2f s", Date().timeIntervalSince(start)))
    print("rows: " + SetupTab.allCases.map { "\($0.rawValue) \(m.snapshot.rows[$0]?.count ?? 0)" }.joined(separator: ", "))
    let found = agentSetupDisagreements(m)
    print("disagreements: \(found.count)")
    found.forEach { print($0) }
    return 0
}
