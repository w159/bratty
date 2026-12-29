import BrattyHooks
import BrattyInspect
import BrattySessions
import Darwin
import Foundation

// Which agent runs in a pane, and which session file it writes. Hooks say so for Claude Code and
// Codex; pi, omp and an agent without hooks are found by their process and their session folders.

extension BrattyPaths {
    /// The `sessions` folders of pi and omp: BRATTY_PI_SESSIONS / BRATTY_OMP_SESSIONS, else the agents'
    /// own. Headless runs read only the ones they name, never the user's.
    var piRoots: [SessionAgent: URL] {
        let env = ProcessInfo.processInfo.environment
        var out = env["BRATTY_HEADLESS"] == "1" ? [:] : SessionIndex.defaultPiRoots()
        for (agent, name) in [(SessionAgent.pi, "BRATTY_PI_SESSIONS"), (.omp, "BRATTY_OMP_SESSIONS")] {
            if let p = env[name], !p.isEmpty { out[agent] = URL(fileURLWithPath: p, isDirectory: true) }
        }
        return out
    }
}

enum AgentSessionFiles {
    /// `<root>/<folder>/<file>.jsonl`, written since `date`: newest first.
    static func recent(in root: URL, since date: Date) -> [(path: String, at: Date)] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
            .flatMap { written(in: root.path + "/" + $0, since: date) }
            .sorted { $0.at > $1.at }
    }

    static func written(in dir: String, since date: Date) -> [(path: String, at: Date)] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).compactMap { name in
            var st = stat()
            let path = dir + "/" + name
            guard name.hasSuffix(".jsonl"), stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
            let at = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
            return at >= date ? (path, at) : nil
        }
    }

    /// Codex keeps its files by day: today's and yesterday's folders.
    static func recentCodex(in home: URL, since date: Date) -> [(path: String, at: Date)] {
        [0, -86400].flatMap { back in
            let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date().addingTimeInterval(back))
            return written(in: home.path + String(format: "/sessions/%04d/%02d/%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0), since: date)
        }.sorted { $0.at > $1.at }
    }

    /// The folder names an agent files sessions of `cwd` under.
    static func folders(_ agent: InspectAgent, cwd: String, home: String = NSHomeDirectory()) -> [String] {
        switch agent {
        case .claude: return [SessionIndex.projectDirectoryName(forCwd: cwd)]
        case .codex: return []
        case .pi, .omp:
            let absolute = "--" + cwd.drop { $0 == "/" }.replacingOccurrences(of: "/", with: "-") + "--"
            guard cwd == home || cwd.hasPrefix(home + "/") else { return [absolute] }
            return [absolute, "-" + cwd.dropFirst(home.count).drop { $0 == "/" }.replacingOccurrences(of: "/", with: "-")]
        }
    }

    /// A session file of `root` the process has open (omp keeps its own open).
    static func open(by pid: pid_t, in root: String) -> String? {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return nil }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * MemoryLayout<proc_fdinfo>.stride))
        let depth = root.split(separator: "/").count + 2
        for fd in fds.prefix(max(0, Int(got)) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var info = vnode_fdinfowithpath()
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, Int32(MemoryLayout<vnode_fdinfowithpath>.size)) > 0
            else { continue }
            let path = withUnsafeBytes(of: info.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if path.hasPrefix(root + "/"), path.hasSuffix(".jsonl"), path.split(separator: "/").count == depth { return path }
        }
        return nil
    }

    static func started(_ pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec))
    }
}

extension BrattyController {
    /// The agent in front in the pane, with hooks or without.
    func agent(in pane: Pane) -> InspectAgent? {
        guard pane.content == nil else { return nil }
        if let known = pane.agentName.flatMap(InspectAgent.init(rawValue:)) { return known }
        let group = pane.surface.foregroundPID
        guard group > 0, let argv = foregroundArgv(pane, group) else { return nil }
        return InspectAgent.allCases.first { ProgramReporter.namesItself($0.rawValue, argv: argv) }
    }

    /// The session file of the agent in the pane. Without hooks it is looked up again every few seconds.
    func sessionFile(of pane: Pane) -> String? {
        if let path = pane.transcriptPath { return path }
        guard let agent = agent(in: pane) else { return nil }
        let group = pane.surface.foregroundPID
        if let last = pane.foundSession, last.group == group, Date().timeIntervalSince(last.at) < 5 { return last.path }
        let path = lookUpSession(agent, group: group, cwd: pane.cwd)
        pane.foundSession = (group, Date(), path)
        return path
    }

    // shortcut: two agents of one kind in the same folder both get its newest file (omp apart, its open
    // file says which), until they report their session.
    private func lookUpSession(_ agent: InspectAgent, group: pid_t, cwd: String?) -> String? {
        guard let pid = ClaudeProcess.representative(ofGroup: group), let started = AgentSessionFiles.started(pid) else { return nil }
        let root: URL? = switch agent {
        case .claude: paths.claudeProjects
        case .codex: nil
        case .pi: paths.piRoots[.pi]
        case .omp: paths.piRoots[.omp]
        }
        guard let root else { return nil }
        if let open = AgentSessionFiles.open(by: pid, in: root.resolvingSymlinksInPath().path) { return open }
        guard let cwd else { return nil }
        return AgentSessionFiles.folders(agent, cwd: cwd)
            .flatMap { AgentSessionFiles.written(in: root.path + "/" + $0, since: started) }
            .max { $0.at < $1.at }?.path
    }
}
