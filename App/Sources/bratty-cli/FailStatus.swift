import Synchronization

// Lives outside main.swift: top-level variables there are main-actor isolated, and `fail` is nonisolated.
private let failStatusBox = Mutex<Int32>(1)

/// `fail`'s exit status (`bratty wait` keeps 1 and 2 for timeout and target gone).
var failStatus: Int32 {
    get { failStatusBox.withLock { $0 } }
    set { failStatusBox.withLock { $0 = newValue } }
}
