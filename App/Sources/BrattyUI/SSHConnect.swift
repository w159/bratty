import AppKit
import BrattyTerminal
import CryptoKit

// A host tab without a shared connection never falls back to this Mac's network: it says so and offers
// "Connect Through <host>", which starts a background master that belongs to the app (ended with the host's
// last tab and at quit). It has its own control socket, so no ssh typed in a pane ever rides on it.

/// A button on a host tab's page.
struct LinkChoice {
    var title: String
    var run: @MainActor () -> Void
}

/// The background master Bratty started for a host.
struct OwnedMaster {
    let process: Process
    let socket: String
    /// ssh's stderr: why it failed, and the server's refusals later.
    let log: URL

    var said: String { String(decoding: (try? Data(contentsOf: log)) ?? Data(), as: UTF8.self) }
}

extension SSHBrowser {
    // MARK: The page

    /// The "no shared connection" page. `here`: what "Open on This Mac" does; never offered for localhost.
    /// `trusted`: the user asked for `url`; a page's own request still asks before a new port after connecting.
    func offerConnect(_ tab: any SSHBrowserTab, _ d: SSHDestination, _ url: URL?, failure: String? = nil,
                      trusted: Bool = true, here: (@MainActor () -> Void)? = nil) {
        let host = d.displayName
        let what = url == nil ? "This tab" : "This link"
        var text = failure.map {
            "Could not connect to \(host) without asking for a password.\n\n\($0)\n\nRun ssh to \(host) again in the pane, then reload."
        } ?? "\(what) needs \(host)\u{2019}s network, and this session has no shared connection.\n\n"
            + "Connecting uses this session\u{2019}s ssh options in the background. It cannot ask for a password."
        if let url, LinkRules.isLoopback(url) { text += "\n\nlocalhost here means \(host), not this Mac." }
        var choices = [LinkChoice(title: "Connect Through \(host)") { [weak self, weak tab] in
            guard let self, let tab else { return }
            Task { await self.connect(tab, d, url, trusted: trusted, here: here) }
        }]
        if url.map(LinkRules.isLoopback) != true, let run = here ?? url.map({ u in { self.openOnThisMac(u) } }) {
            choices.append(LinkChoice(title: "Open on This Mac", run: run))
        }
        tab.showChoices(text, for: url, choices)
        tab.failedTrusted = trusted
    }

    /// The "Connect Through" button.
    func connect(_ tab: any SSHBrowserTab, _ d: SSHDestination, _ url: URL?, trusted: Bool = true,
                 here: (@MainActor () -> Void)? = nil) async {
        tab.showChoices("Connecting to \(d.displayName)\u{2026}", for: url, [])
        tab.failedTrusted = trusted
        let failure = await serialized(d) { await self.startMaster(d) }
        // Closed while ssh was connecting: the close ends the master.
        guard destination(of: tab) == d else { return }
        if let failure { return offerConnect(tab, d, url, failure: failure, trusted: trusted, here: here) }
        guard let url else { return tab.clearProblem() }
        await show(url, in: tab, d, trusted: trusted)
    }

    // MARK: The background master

    private func ownSocket(_ d: SSHDestination) -> String? {
        let key = ([d.destination] + d.options).joined(separator: "\0")
        let name = SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        // Shorter than the pane's %C, so it fits wherever that does.
        return controlDirectory.map { "\($0)/b-\(name)" }
    }

    /// nil: there is a shared connection now. Else ssh's reason.
    private func startMaster(_ d: SSHDestination) async -> String? {
        if await master(d) != nil { return nil }
        stopMaster(d)
        guard let socket = ownSocket(d) else { return "There is no safe directory for the control socket." }
        // One a crash left behind.
        _ = await ssh(["-F", "none", "-S", socket, "-O", "exit", "--", d.destination])
        try? FileManager.default.removeItem(atPath: socket)
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("bratty-master-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let errors = try? FileHandle(forWritingTo: log) else { return "Could not create a temporary file." }
        defer { try? errors.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: SSHProcess.tool("BRATTY_SSH_BIN", "/usr/bin/ssh", environment))
        // Ahead of the pane's own options: ssh keeps the first value it gets.
        let ours = ["ControlMaster=yes", "ControlPath=\(socket)", "ControlPersist=no", "BatchMode=yes",
                    "ConnectTimeout=\(connectTimeout)", "StrictHostKeyChecking=yes", "ForwardAgent=no", "ForwardX11=no",
                    "ClearAllForwardings=yes", "PermitLocalCommand=no"]
        process.arguments = ["-N", "-a", "-x"] + ours.flatMap { ["-o", $0] } + d.options + ["--", d.destination]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        do { try process.run() } catch {
            try? FileManager.default.removeItem(at: log)
            return error.localizedDescription
        }
        let own = OwnedMaster(process: process, socket: socket, log: log)
        owned[d] = own
        let deadline = ContinuousClock.now + connectDeadline
        while process.isRunning, ContinuousClock.now < deadline {
            if await check(d, socket: socket) != nil { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let lines = own.said.split(whereSeparator: \.isNewline).suffix(4).joined(separator: "\n")
        let timedOut = process.isRunning
        stopMaster(d)
        if !lines.isEmpty { return String(lines.prefix(400)) }
        return timedOut ? "ssh did not connect in time." : "ssh ended with status \(process.terminationStatus)."
    }

    /// End our master for `d`, if there is one.
    func stopMaster(_ d: SSHDestination) {
        guard let own = owned.removeValue(forKey: d) else { return }
        try? FileManager.default.removeItem(at: own.log)
        let process = own.process
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// Quit: none may outlive the app.
    func stopAllMasters() {
        let running = owned.values.map(\.process)
        for d in Array(owned.keys) { stopMaster(d) }
        let deadline = Date().addingTimeInterval(2)
        while running.contains(where: \.isRunning), Date() < deadline { usleep(20_000) }
        for process in running where process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    /// At start: a crash leaves our masters running. Ends those with a `b-` socket in our control directory.
    func endLeftoverMasters() async {
        guard let dir = controlDirectory, let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
        for name in names where name.hasPrefix("b-") {
            let path = dir + "/" + name
            var info = stat()
            // One started since this began is not a leftover.
            guard !owned.values.contains(where: { $0.socket == path }),
                  lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK else { continue }
            // With -S the destination is only a required word.
            _ = await ssh(["-F", "none", "-S", path, "-O", "exit", "--", "leftover"])
        }
    }

    // MARK: Refusals

    /// A host tab's load failed or hangs: did the server refuse the connection? nil: keep WebKit's own error.
    func explain(_ url: URL, in tab: AnyObject) async -> (text: String, choices: [LinkChoice])? {
        guard LinkRules.isWeb(url), let d = destination(of: tab), let route = route(of: d),
              preferences().proxy || LinkRules.isLoopback(url) else { return nil }
        var name = url.host(percentEncoded: false) ?? ""
        var port = LinkRules.port(url)
        if LinkRules.isLoopback(url) {
            name = "localhost"
            port = route.forwards.first { $0.value == port }?.key ?? port
        }
        if name.contains(":"), !name.hasPrefix("[") { name = "[\(name)]" }
        // The same connection, asked for one channel to that address: ssh says whether it can.
        let tool = SSHProcess.tool("BRATTY_SSH_BIN", "/usr/bin/ssh", environment)
        let arguments = ["-F", "none", "-S", route.socket, "-o", "BatchMode=yes", "-W", "\(name):\(port)", "--", d.destination]
        let probe = Task { try? await SSHProcess.run(tool, arguments) }
        let limit = Task {
            try await Task.sleep(for: .seconds(5))
            probe.cancel()
        }
        let result = await probe.value
        limit.cancel()
        guard let result, result.status != 0 else { return nil }
        let reasons = ["administratively prohibited", "open failed", "refused by peer"]
        func reason(_ said: String) -> Substring? {
            said.split(whereSeparator: \.isNewline).last { l in reasons.contains { l.contains($0) } }
        }
        guard var line = reason(result.err) else { return nil }
        // Our own master also logs why the server said no; the pane's master writes to the pane.
        if let own = owned[d], own.socket == route.socket, let logged = reason(own.said) { line = logged }
        let host = d.displayName
        let text = line.contains("administratively prohibited")
            ? "\(host) refused to forward the connection: AllowTcpForwarding is off on the server, or this address is not permitted."
            : "\(host) could not open a connection to \(name):\(port). Either nothing answers there, or the server does not allow forwarding (AllowTcpForwarding)."
        let here = LinkRules.isLoopback(url) ? [] : [LinkChoice(title: "Open on This Mac") { self.openOnThisMac(url) }]
        return (text + "\n\n" + String(line.prefix(300)), here)
    }
}

extension BrattyController {
    /// The host whose network a link from `pane` needs: its ssh session, or the host its tab already uses.
    /// ssh inside a local tmux is not seen here: a clicked link asks tmux (TmuxSSH.swift).
    func linkDestination(for pane: Pane) -> SSHDestination? {
        if let tab = pane.content as? BrowserTab { return (linkBrowser ?? .shared).destination(of: tab) }
        if let editor = pane.content as? RemoteEditor { return (editor.fileSystem as? SFTPFileSystem)?.destination }
        guard pane.content == nil else { return nil }
        if let sshArgumentsProvider {
            return sshArgumentsProvider(pane).flatMap { SSHSession.destination(forArguments: $0) }
        }
        return SSHSession.linkDestination(foregroundPID: pane.surface.foregroundPID)
    }

    /// The status line under Settings > Browser.
    func sshShareStatus() async -> String {
        guard let pane = model.selected?.focusedPane, let d = linkDestination(for: pane) else {
            return "Current pane: not in an ssh session."
        }
        return await (linkBrowser ?? .shared).isShared(d)
            ? "Current pane: the ssh session to \(d.displayName) is shared, so its links use that server\u{2019}s network."
            : "Current pane: the ssh session to \(d.displayName) is not shared. A link will ask to connect first."
    }
}
