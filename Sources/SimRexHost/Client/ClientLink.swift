import Foundation
import SimRexCore
import Synchronization

final class ClientLink: Sendable {
    enum Reply: Sendable {
        case welcome(HostWelcome)
        case result(JSONValue)
    }

    typealias Waiter = CheckedContinuation<Reply, any Error>

    static let welcomeIdentifier = HostWire.handshakeRequest

    private struct State {
        var waiters: [Int: Waiter] = [:]
        var client: Int?
        var buildProgress: [Int: @Sendable (String) -> Void] = [:]
        var lastIdentifier = ClientLink.welcomeIdentifier
        var revision = 0
        var closure: ToolFailure?
    }

    private let socket: URL
    private let feed: AsyncStream<HostEvent>.Continuation
    private let state = Mutex(State())

    init(socket: URL, feed: AsyncStream<HostEvent>.Continuation) {
        self.socket = socket
        self.feed = feed
    }

    var revision: Int { state.withLock { $0.revision } }
    var isOpen: Bool { state.withLock { $0.closure == nil } }

    func nextIdentifier() -> Int {
        state.withLock { state in
            state.lastIdentifier += 1
            return state.lastIdentifier
        }
    }

    func exchange(_ identifier: Int, operation: String, within limit: Duration, send: @Sendable () -> Bool) async throws -> Reply {
        let timer = Task {
            try? await Task.sleep(for: limit)
            if !Task.isCancelled { self.fail(identifier, with: HostFailure.noAnswer(operation, after: limit)) }
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                guard enroll(waiter, as: identifier, operation: operation) else { return }
                if !send() {
                    fail(identifier, with: Undelivered(failure: HostFailure.connectionLost(socket, reason: "the request could not be written")))
                }
            }
        } onCancel: {
            fail(identifier, with: CancellationError())
        }
    }

    func receive(_ frame: WireFrame) {
        switch frame {
        case .welcome(let welcome):
            state.withLock { $0.client = welcome.client }
            settle(Self.welcomeIdentifier, revision: welcome.revision, with: .success(.welcome(welcome)))
        case .response(let response):
            settle(response.id, revision: response.revision, with: response.error.map { .failure($0) } ?? .success(.result(response.result ?? .null)))
        case .event(let event):
            if event.name == EventName.note, event.data["tool"] == "app_build_run",
               let client = event.data["client_id"].intValue, let text = event.data["text"].stringValue {
                let report = state.withLock { state in
                    state.client == client && state.buildProgress.count == 1 ? state.buildProgress.values.first : nil
                }
                report?(text)
            }
            feed.yield(event)
        case .hello, .request:
            break
        }
    }

    func shut(reason: String) {
        let failure = HostFailure.connectionLost(socket, reason: reason)
        let waiters = state.withLock { state -> [Waiter] in
            defer { state.waiters = [:] }
            state.buildProgress = [:]
            state.closure = state.closure ?? failure
            return Array(state.waiters.values)
        }
        for waiter in waiters { waiter.resume(throwing: failure) }
        feed.finish()
    }

    private func enroll(_ waiter: Waiter, as identifier: Int, operation: String) -> Bool {
        let refusal: (any Error)? = state.withLock { state in
            if let closure = state.closure { return Undelivered(failure: closure) }
            if Task.isCancelled { return CancellationError() }
            state.waiters[identifier] = waiter
            if operation == "app_build_run" { state.buildProgress[identifier] = ProgressScope.report }
            return nil
        }
        guard let refusal else { return true }
        waiter.resume(throwing: refusal)
        return false
    }

    private func fail(_ identifier: Int, with error: any Error) {
        state.withLock { state in
            state.buildProgress[identifier] = nil
            return state.waiters.removeValue(forKey: identifier)
        }?.resume(throwing: error)
    }

    private func settle(_ identifier: Int, revision: Int, with result: Result<Reply, ToolFailure>) {
        let waiter = state.withLock { state -> Waiter? in
            state.revision = max(state.revision, revision)
            state.buildProgress[identifier] = nil
            return state.waiters.removeValue(forKey: identifier)
        }
        waiter?.resume(with: result.mapError { $0 as any Error })
    }
}
