import Foundation
import Synchronization

final class FocusRegistry: Sendable {
    private struct State {
        var executablesByBundle: [String: String] = [:]
        var focused: Set<String> = []
    }

    let changes: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation
    private let state = Mutex(State())

    init() {
        (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    var executables: [String] {
        state.withLock { $0.focused.sorted() }
    }

    func holds(_ executable: String) -> Bool {
        state.withLock { $0.focused.contains(executable) }
    }

    func executable(forBundle bundleID: String) -> String? {
        state.withLock { $0.executablesByBundle[bundleID] }
    }

    func remember(executable: String, forBundle bundleID: String) {
        state.withLock { $0.executablesByBundle[bundleID] = executable }
    }

    func focus(on executable: String) {
        let inserted = state.withLock { $0.focused.insert(executable).inserted }
        if inserted { continuation.yield() }
    }
}
