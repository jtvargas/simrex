import Foundation
import Synchronization

final class SocketListener: Sendable {
    private struct State {
        let source: any DispatchSourceRead
        var closed = false
    }

    private let descriptor: Int32
    private let state: Mutex<State>
    private let onAccept: @Sendable (Int32) -> Void

    init(descriptor: Int32, onAccept: @escaping @Sendable (Int32) -> Void) {
        self.descriptor = descriptor
        self.onAccept = onAccept
        state = Mutex(State(source: DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: DispatchQueue(label: "simrex.host.listener"))))
        state.withLock { state in
            state.source.setEventHandler { self.acceptPending() }
            state.source.setCancelHandler { Darwin.close(descriptor) }
            state.source.resume()
        }
    }

    func close() {
        state.withLock { state in
            guard !state.closed else { return }
            state.closed = true
            state.source.cancel()
        }
    }

    private func acceptPending() {
        while true {
            let client = accept(descriptor, nil, nil)
            if client >= 0 {
                if UnixSocket.prepare(client) { onAccept(client) } else { Darwin.close(client) }
            } else if errno != EINTR {
                return
            }
        }
    }
}
