import Foundation
import SimRexCore
import Synchronization

public final class HostEventHub: EventSink {
    private struct Subscriber {
        let topics: Set<String>
        let deliver: @Sendable (Data) -> Void

        func wants(_ event: HostEvent, as client: Int) -> Bool {
            event.origin != client && (topics.contains(HostEventHub.everything) || topics.contains(event.name))
        }
    }

    private struct State {
        var subscribers: [Int: Subscriber] = [:]
        var observers: [@Sendable (HostEvent) -> Void] = []
    }

    private static let everything = "*"
    private let state = Mutex(State())

    public init() {}

    public func publish(_ event: HostEvent) {
        let (observers, deliveries) = state.withLock { state in
            (state.observers, state.subscribers.compactMap { $0.value.wants(event, as: $0.key) ? $0.value.deliver : nil })
        }
        for observer in observers { observer(event) }
        guard !deliveries.isEmpty, let line = try? WireFrame.event(event).line(), line.count <= LineFramer.maximumLineBytes else { return }
        for deliver in deliveries { deliver(line) }
    }

    func observe(_ observer: @escaping @Sendable (HostEvent) -> Void) {
        state.withLock { $0.observers.append(observer) }
    }

    func subscribe(client: Int, topics: [String], deliver: @escaping @Sendable (Data) -> Void) {
        guard !topics.isEmpty else { return }
        state.withLock { $0.subscribers[client] = Subscriber(topics: Set(topics), deliver: deliver) }
    }

    func unsubscribe(client: Int) {
        state.withLock { $0.subscribers[client] = nil }
    }
}
