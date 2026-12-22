import Darwin
import Foundation

/// The repositories below a folder. Pruned while walking: dependency and build folders, hidden
/// folders, symlinks and the inside of a found repo are never opened.
public enum RepoScanner {
    private static let skipped: Set<String> = ["node_modules", "build", "vendor", "Pods", "DerivedData",
                                               "venv", "Library"]

    public static func find(in root: String, maxDepth: Int = 6) -> [String] {
        var found: [String] = []
        func walk(_ path: String, depth: Int) {
            guard let dir = opendir(path) else { return }
            var folders: [String] = []
            var isRepo = false
            while let entry = readdir(dir) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) {
                    String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
                }
                if name == ".git" { isRepo = isRepo || self.isRepo(path + "/.git") }
                // Every hidden folder, .build, .venv and .cache among them.
                if name.hasPrefix(".") || skipped.contains(name) { continue }
                var type = Int32(entry.pointee.d_type)
                if type == DT_UNKNOWN {
                    var st = stat()
                    if lstat(path + "/" + name, &st) == 0, st.st_mode & S_IFMT == S_IFDIR { type = DT_DIR }
                }
                if type == DT_DIR { folders.append(name) }
            }
            closedir(dir)
            if isRepo {
                found.append(path)
            } else if depth < maxDepth {
                for name in folders { walk(path + "/" + name, depth: depth + 1) }
            }
        }
        walk((root as NSString).standardizingPath, depth: 0)
        return found.sorted()
    }

    /// A `.git` directory, or the `.git` file of a worktree (a submodule's points elsewhere).
    private static func isRepo(_ git: String) -> Bool {
        var st = stat()
        guard lstat(git, &st) == 0 else { return false }
        if st.st_mode & S_IFMT == S_IFDIR { return true }
        guard st.st_mode & S_IFMT == S_IFREG, st.st_size < 4096,
              let text = try? String(contentsOfFile: git, encoding: .utf8) else { return false }
        return text.hasPrefix("gitdir:") && text.contains("/worktrees/")
    }
}
