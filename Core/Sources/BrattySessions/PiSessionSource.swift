import Foundation
import BrattyTranscript

// pi and omp sessions in History, read with `PiSession`. Their files are only ever read (and moved to
// the Trash on an explicit hard delete); they are not archived: neither agent cleans them up.

extension SessionIndex {
    /// `~/.pi/agent/sessions` and `~/.omp/agent/sessions`.
    public static func defaultPiRoots() -> [SessionAgent: URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [.pi: home.appendingPathComponent(".pi/agent/sessions", isDirectory: true),
                .omp: home.appendingPathComponent(".omp/agent/sessions", isDirectory: true)]
    }

    /// Every `<folder>/<timestamp>_<id>.jsonl`; what lies deeper belongs to a session (its subagents).
    func scanPi() -> [FileInfo] {
        let fm = FileManager.default
        var out: [FileInfo] = []
        for (agent, root) in piRoots {
            for folder in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
                let dir = root.appendingPathComponent(folder, isDirectory: true)
                for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                    guard let id = PiSession.id(fileName: name) else { continue }
                    let url = dir.appendingPathComponent(name)
                    guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                          attrs[.type] as? FileAttributeType == .typeRegular else { continue }
                    out.append(FileInfo(
                        id: id, projectDir: "\(agent.rawValue)/\(folder)", url: url,
                        size: (attrs[.size] as? NSNumber)?.intValue ?? 0,
                        mtime: (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0,
                        inode: (attrs[.systemFileNumber] as? NSNumber)?.intValue ?? 0,
                        agent: agent))
                }
            }
        }
        return out
    }
}
