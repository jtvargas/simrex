import Foundation
import Synchronization

final class SignalTrap: Sendable {
    private let sources: Mutex<[any DispatchSourceSignal]>

    init(_ signals: [Int32], handler: @escaping @Sendable (Int32) -> Void) {
        sources = Mutex(signals.map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global(qos: .userInitiated))
            source.setEventHandler { handler(number) }
            source.resume()
            return source
        })
    }
}

enum Interrupt {
    enum Reaction: Sendable {
        case stop(String)
        case cancel(aftermath: String)
        case finish(notice: String, stopped: String)
    }

    private struct State {
        var work: Task<Void, Never>?
        var reaction: Reaction?
        var trap: SignalTrap?
        var received = false
        var unwound = false
    }

    static let exitCode: Int32 = 130
    private static let unwindPatience = Duration.seconds(10)
    private static let state = Mutex(State())

    static var received: Bool { state.withLock { $0.received } }

    static func cancels(_ work: Task<Void, Never>) {
        state.withLock { $0.work = work }
    }

    static func arm(_ reaction: Reaction) {
        state.withLock { state in
            state.reaction = reaction
            guard state.trap == nil else { return }
            state.trap = SignalTrap([SIGINT]) { _ in react() }
        }
    }

    static func settle() {
        let reaction = state.withLock { state -> Reaction? in
            state.unwound = true
            return state.received ? state.reaction : nil
        }
        guard case .cancel(let aftermath) = reaction else { return }
        leave(saying: aftermath)
    }

    private static func react() {
        let (reaction, first, work) = state.withLock { state -> (Reaction?, Bool, Task<Void, Never>?) in
            defer { state.received = true }
            return (state.reaction, !state.received, state.work)
        }
        switch (reaction, first) {
        case (.stop(let message), _): leave(saying: message)
        case (.finish(let notice, _), true): Ticker.interject(notice)
        case (.finish(_, let stopped), false): leave(saying: stopped)
        case (.cancel, true):
            work?.cancel()
            Task.detached {
                try? await Task.sleep(for: unwindPatience)
                guard !state.withLock({ $0.unwound }) else { return }
                leave(saying: "interrupted · the operation did not stop within \(Int(unwindPatience.components.seconds)) s; run simrex list to see what is left")
            }
        case (.cancel, false), (nil, _): leave(saying: "interrupted")
        }
    }

    private static func leave(saying message: String) -> Never {
        Ticker.interject(message)
        exit(exitCode)
    }
}
