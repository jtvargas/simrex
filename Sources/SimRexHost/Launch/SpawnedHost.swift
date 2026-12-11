import Foundation
import Synchronization

struct HostExit: Sendable {
    let raw: Int32

    var signal: Int32 { raw & 0x7f }

    var description: String {
        signal == 0 ? "exited with status \((raw >> 8) & 0xff)" : "was killed by signal \(signal)"
    }
}

final class SpawnedHost: Sendable {
    private struct State {
        var status: Int32?
        var watch: (any DispatchSourceProcess)?
    }

    let pid: pid_t
    private let state: Mutex<State>

    init(pid: pid_t) {
        self.pid = pid
        state = Mutex(State(watch: DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global())))
        state.withLock { state in
            state.watch?.setEventHandler { _ = self.exit() }
            state.watch?.resume()
        }
    }

    func exit() -> HostExit? {
        state.withLock { state in
            if state.status == nil {
                var raw: Int32 = 0
                guard waitpid(pid, &raw, WNOHANG) == pid else { return nil }
                state.status = raw
                state.watch?.cancel()
                state.watch = nil
            }
            return state.status.map(HostExit.init)
        }
    }
}

enum HostLog {
    private static let tailBytes: UInt64 = 2048

    static func lastLine(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), (try? handle.seek(toOffset: size > tailBytes ? size - tailBytes : 0)) != nil,
              let tail = try? handle.readToEnd() else { return nil }
        return String(decoding: tail, as: UTF8.self).split(whereSeparator: \.isNewline).last.map(String.init)
    }
}
