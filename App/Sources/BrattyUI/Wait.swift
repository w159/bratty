import Foundation
import BrattyHooks

/// One `bratty wait` in progress: its connection stays open until the target reaches the state (or
/// is gone, or the CLI hangs up on its timeout). Nothing runs for it in between: a pane's state
/// change schedules one look at every wait (`Pane.agentStateChanged`), and so does a pane closing.
struct PaneWait {
    let target: String
    let until: WaitUntil
    /// The target's state when the wait began (`--until any`).
    let initial: String
    /// `--until any`: the target's state differed from `initial` at some change, even one undone
    /// before the coalesced look (needs input -> running -> needs input in one runloop turn).
    var changed = false
    /// The caller may not read pane text (`readDenied`): the answer leaves the reply out.
    let withhold: Bool
    let reply: ([String: Any]) -> Void
}

extension BrattyController {
    /// `{"cmd":"wait","target":"<pane or workspace id>","until":"done"}`: answered now if the
    /// target is already there (or doesn't exist), else once it is. Returns a cancel for when the
    /// CLI leaves first.
    func startWait(_ req: [String: Any], reply: @escaping ([String: Any]) -> Void) -> () -> Void {
        guard let target = req["target"] as? String, !target.isEmpty else {
            reply(["ok": false, "error": "wait needs a pane or workspace id"])
            return {}
        }
        guard let until = WaitUntil(rawValue: req["until"] as? String ?? "settled") else {
            reply(["ok": false, "error": "--until is idle, done, needs-you, settled (the default), any or finished"])
            return {}
        }
        if until == .finished, pane(id: target) == nil, model.workspaces.contains(where: { $0.id == target }) {
            reply(["ok": false, "error": "--until finished needs a pane id, not a workspace"])
            return {}
        }
        guard let now = waitState(target, until) else {
            reply(["ok": true, "gone": true])
            return {}
        }
        let withhold = readDenied(req) != nil
        if until.reached(now.state, fresh: now.fresh, changed: false) {
            reply(waitAnswer(target, until, withhold: withhold))
            return {}
        }
        let id = nextWaitID
        nextWaitID += 1
        waits[id] = PaneWait(target: target, until: until, initial: now.state, withhold: withhold, reply: reply)
        model.onAgentStateChange = { [weak self] p in self?.agentStateChanged(p) }
        return { [weak self] in self?.endWait(id) }
    }

    private func endWait(_ id: Int) {
        waits[id] = nil
        if waits.isEmpty { model.onAgentStateChange = nil }
    }

    /// Every state change, as it happens: an `any` wait on this pane (or its workspace) notes a
    /// change now, the rest is looked at once per runloop turn.
    func agentStateChanged(_ p: Pane) {
        for (id, w) in waits where w.until == .any && !w.changed && (w.target == p.id || w.target == p.workspace?.id) {
            if waitState(w.target)?.state != w.initial { waits[id]?.changed = true }
        }
        scheduleWaitCheck()
    }

    /// Once per runloop turn: a hook event sets a pane's state, then its failed flag and detail.
    func scheduleWaitCheck() {
        guard !waits.isEmpty, !waitsScheduled else { return }
        waitsScheduled = true
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.checkWaits() } }
    }

    func checkWaits() {
        waitsScheduled = false
        for (id, w) in waits {
            guard let now = waitState(w.target, w.until) else {
                endWait(id)
                w.reply(["ok": true, "gone": true])
                continue
            }
            guard w.until.reached(now.state, fresh: now.fresh, changed: w.changed || now.state != w.initial) else { continue }
            endWait(id)
            w.reply(waitAnswer(w.target, w.until, withhold: w.withhold))
        }
    }

    /// The target's state as `bratty list` names it, and whether it came after the last input Bratty
    /// typed there. A workspace: the state its sidebar row shows. nil: no such pane or workspace.
    /// `until == .finished`: `fresh` is whether a shell command finished after that input instead.
    func waitState(_ target: String, _ until: WaitUntil = .settled) -> (state: String, fresh: Bool)? {
        let panes: [Pane]
        let state: String
        if let p = pane(id: target) {
            panes = [p]
            state = p.display.stateName
        } else if let ws = model.workspaces.first(where: { $0.id == target }) {
            panes = ws.panes
            state = ws.display.stateName
        } else {
            return nil
        }
        let sent = panes.compactMap(\.lastSentAt).max() ?? .distantPast
        if until == .finished { return (state, panes.contains { $0.lastCommandFinishedAt.map { $0 >= sent } ?? false }) }
        return (state, panes.contains { $0.stateChangedAt >= sent })
    }

    /// What `bratty wait` prints: the state, and which pane it is about (a workspace: the pane its row
    /// shows), with that pane's agent, session and last reply when known (`withhold`: no reply, `replyWithheld` instead).
    func waitAnswer(_ target: String, _ until: WaitUntil = .settled, withhold: Bool = false) -> [String: Any] {
        let ws = pane(id: target)?.workspace ?? model.workspaces.first { $0.id == target }
        let shown = ws?.display
        let p = pane(id: target)
            ?? ws?.panes.filter { $0.display == shown }.max { ($0.lastAlertAt ?? .distantPast) < ($1.lastAlertAt ?? .distantPast) }
        var out: [String: Any] = ["ok": true, "state": waitState(target)?.state ?? "idle", "workspace": ws?.id ?? "", "pane": p?.id ?? ""]
        if let p {
            out["agent"] = p.agentName ?? ""
            out["session"] = p.claudeSessionID ?? ""
            if withhold { out["replyWithheld"] = true } else { out["reply"] = reply(p) ?? "" }
            out["detail"] = p.display.detail ?? ""
            if until == .finished {
                // The shell's own code is data, absent when it gave none.
                if let code = p.lastCommandExit { out["exit"] = code }
                if let d = p.lastCommandDuration { out["durationMs"] = Int((d * 1000).rounded()) }
            }
        }
        return out
    }

    /// The reply of the pane's current turn, never the one before: a codex reporting its own
    /// state has it per turn (its done can come before the Stop hook with the text); otherwise
    /// the last Stop's, if it came after the last prompt.
    func reply(_ p: Pane) -> String? {
        if p.codexReport != nil { return p.codexTurnReply }
        guard let at = p.lastReplyAt, at >= (p.promptAt ?? 0) else { return nil }
        return p.lastReply
    }
}
