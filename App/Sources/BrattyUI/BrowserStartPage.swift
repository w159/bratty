import AppKit
import BrattyTokens
import Darwin

private typealias T = BrattyTokens

/// Pages visited in a workspace this run, newest first.
/// ponytail: in memory only; persist when the owner wants history across launches.
@MainActor enum RecentPages {
    private static var table: [String: [(url: URL, title: String)]] = [:]
    static func list(_ workspace: String) -> [(url: URL, title: String)] { table[workspace] ?? [] }
    static func add(_ url: URL, title: String, to workspace: String) {
        var list = table[workspace] ?? []
        list.removeAll { $0.url == url }
        list.insert((url, title), at: 0)
        table[workspace] = Array(list.prefix(6))
    }
}

/// TCP ports that processes started from Bratty's panes listen on.
/// ponytail: Bratty's descendants only; a server inside a detached tmux is not listed.
enum LocalServers {
    struct Server: Sendable, Equatable { var port: UInt16; var name: String }

    /// `folders`: the workspace's pane folders; a server counts when it runs in one of them (or below,
    /// unless the folder is the home folder or "/").
    static func find(folders: [String], root: pid_t = getpid()) -> [Server] {
        var queue = [root], found: [Server] = [], seen: Set<UInt16> = []
        let home = NSHomeDirectory()
        while let parent = queue.popLast(), queue.count < 512 {
            var children = [pid_t](repeating: 0, count: 256)
            _ = proc_listchildpids(parent, &children, Int32(children.count * MemoryLayout<pid_t>.stride))
            for pid in children where pid > 0 {
                queue.append(pid)
                let ports = listening(pid)
                guard !ports.isEmpty, let cwd = folder(of: pid),
                      folders.contains(where: { cwd == $0 || ($0 != home && $0 != "/" && cwd.hasPrefix($0 + "/")) }) else { continue }
                var name = [CChar](repeating: 0, count: 64)
                proc_name(pid, &name, UInt32(name.count))
                let label = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                for port in ports where seen.insert(port).inserted { found.append(Server(port: port, name: label)) }
            }
        }
        return found.sorted { $0.port < $1.port }
    }

    private static func folder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func listening(_ pid: pid_t) -> [UInt16] {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 8)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard used > 0 else { return [] }
        return fds.prefix(Int(used) / stride).compactMap { fd in
            guard fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return nil }
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == Int32(SOCKINFO_TCP),
                  info.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { return nil }
            return UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport).byteSwapped
        }
    }
}

/// What a new tab shows, and what covers the web view until its first page has painted (no white flash).
final class BrowserStartPage: FlippedView {
    var open: (URL) -> Void = { _ in }
    private var links: [(button: ThemedButton, url: URL)] = []
    private var headings: [NSTextField] = []
    private let title = NSTextField(labelWithString: "New Tab")
    private let hint = NSTextField(labelWithString: "Type an address or a search above.")
    private var sections: [(String, [(String, URL)])] = []
    /// Loading the first page: only the background.
    var blank = false { didSet { arrange() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = T.Typography.pageTitle.nsFont
        title.textColor = T.Colors.textPrimary.nsColor
        hint.font = T.Typography.body.nsFont
        hint.textColor = T.Colors.textTertiary.nsColor
        addSubview(title)
        addSubview(hint)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(servers: [LocalServers.Server], recent: [(url: URL, title: String)]) {
        sections = []
        let open = servers.compactMap { s in
            URL(string: "http://localhost:\(s.port)").map { ("localhost:\(s.port)    \(s.name)", $0) }
        }
        if !open.isEmpty { sections.append(("Open servers", open)) }
        if !recent.isEmpty {
            sections.append(("Recent", recent.map { ($0.title.isEmpty ? $0.url.absoluteString : "\($0.title)    \($0.url.host ?? "")", $0.url) }))
        }
        arrange()
    }

    private func arrange() {
        links.forEach { $0.button.removeFromSuperview() }
        headings.forEach { $0.removeFromSuperview() }
        links = []
        headings = []
        title.isHidden = blank
        hint.isHidden = blank
        for (name, entries) in blank ? [] : sections {
            let heading = NSTextField(labelWithString: name)
            heading.font = T.Typography.sectionHeader.nsFont
            heading.textColor = T.Colors.textTertiary.nsColor
            headings.append(heading)
            addSubview(heading)
            for (label, url) in entries {
                let b = ThemedButton(title: label, look: .row)
                b.target = self
                b.action = #selector(clicked(_:))
                b.tag = links.count
                b.identifier = NSUserInterfaceItemIdentifier(name)
                links.append((b, url))
                addSubview(b)
            }
        }
        needsLayout = true
        needsDisplay = true
    }

    @objc private func clicked(_ sender: NSButton) {
        if links.indices.contains(sender.tag) { open(links[sender.tag].url) }
    }

    override func layout() {
        super.layout()
        let width = max(0, min(440, bounds.width - 48)), x = (bounds.width - width) / 2
        var y = max(32, bounds.height * 0.18)
        title.frame = NSRect(x: x, y: y, width: width, height: 28)
        hint.frame = NSRect(x: x, y: y + 34, width: width, height: 16)
        y += 78
        for heading in headings {
            heading.frame = NSRect(x: x + 11, y: y, width: width - 11, height: 14)
            y += 22
            for link in links where link.button.identifier?.rawValue == heading.stringValue {
                link.button.frame = NSRect(x: x, y: y, width: width, height: 30)
                y += 32
            }
            y += 18
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        T.Colors.windowBackground.nsColor.setFill()
        bounds.intersection(dirtyRect).fill()
    }
}
