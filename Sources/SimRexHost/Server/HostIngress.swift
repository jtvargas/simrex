import Foundation
import SimRexCore
import Synchronization

final class HostIngress: Sendable {
    final class Permit: Sendable {
        private let budget: Budget
        private let client: Int
        private let bytes: Int

        fileprivate init(_ budget: Budget, client: Int, bytes: Int) {
            self.budget = budget
            self.client = client
            self.bytes = bytes
        }

        deinit { budget.release(client: client, bytes: bytes) }
    }

    fileprivate final class Budget: Sendable {
        private struct Usage {
            var count = 0
            var bytes = 0

            mutating func adjust(_ count: Int, _ bytes: Int) {
                self.count += count
                self.bytes += bytes
            }
        }

        private struct State {
            var total = Usage()
            var clients: [Int: Usage] = [:]
        }

        private let perClient: Usage
        private let total: Usage
        private let state = Mutex(State())

        init(perClient: Int, total: Int, clientBytes: Int, totalBytes: Int) {
            self.perClient = Usage(count: perClient, bytes: clientBytes)
            self.total = Usage(count: total, bytes: totalBytes)
        }

        func claim(client: Int, bytes: Int) -> Permit? {
            state.withLock { state in
                let used = state.clients[client] ?? Usage()
                guard used.count < perClient.count, used.bytes + bytes <= perClient.bytes,
                      state.total.count < total.count, state.total.bytes + bytes <= total.bytes else { return nil }
                state.clients[client, default: Usage()].adjust(1, bytes)
                state.total.adjust(1, bytes)
                return Permit(self, client: client, bytes: bytes)
            }
        }

        func release(client: Int, bytes: Int) {
            state.withLock { state in
                state.total.adjust(-1, -bytes)
                state.clients[client]?.adjust(-1, -bytes)
                if state.clients[client]?.count == 0 { state.clients[client] = nil }
            }
        }
    }

    final class Connection: Sendable {
        private let descriptor: Mutex<Int32>
        let admission: Permit

        fileprivate init(_ descriptor: Int32, admission: Permit) {
            self.descriptor = Mutex(descriptor)
            self.admission = admission
        }

        func takeDescriptor() -> Int32 {
            descriptor.withLock { value in
                defer { value = -1 }
                return value
            }
        }

        deinit {
            let remaining = takeDescriptor()
            if remaining >= 0 { Darwin.close(remaining) }
        }
    }

    private let connections = Budget(perClient: 64, total: 64, clientBytes: 0, totalBytes: 0)
    private let control = Budget(perClient: 64, total: 256, clientBytes: 64 << 10, totalBytes: 1 << 20)
    private let status = Budget(perClient: 4, total: 16, clientBytes: 1 << 20, totalBytes: 4 << 20)
    private let interactive = Budget(perClient: 16, total: 64, clientBytes: LineFramer.maximumLineBytes, totalBytes: 32 << 20)
    private let tools: Budget
    private let partialBytes = Mutex(0)

    init(_ options: HostOptions) {
        tools = Budget(perClient: options.requestsPerClient, total: options.requestsTotal,
                       clientBytes: LineFramer.maximumLineBytes, totalBytes: 64 << 20)
    }

    func accept(_ descriptor: Int32) -> Connection? {
        guard let admission = connections.claim(client: 0, bytes: 0) else {
            if let line = refusal(request: HostWire.handshakeRequest) {
                _ = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
            }
            Darwin.close(descriptor)
            return nil
        }
        return Connection(descriptor, admission: admission)
    }

    func receive(_ frame: WireFrame, bytes: Int, client: Int, post: HostSignal.Post) -> Data? {
        let budget: Budget
        let id: Int
        switch frame {
        case .hello:
            id = HostWire.handshakeRequest
            budget = control
        case .request(let request):
            id = request.id
            switch request.method {
            case HostMethod.cancel, HostMethod.stop, HostMethod.renew: budget = control
            case HostMethod.status, HostMethod.settle: budget = status
            default: budget = request.method.hasPrefix("input_") ? interactive : tools
            }
        default: return nil
        }
        guard let permit = budget.claim(client: client, bytes: bytes) else { return refusal(request: id) }
        post(.frame(client, frame, permit))
        return nil
    }

    func retainPartial(_ count: Int) throws {
        try partialBytes.withLock { bytes in
            guard bytes + count <= 64 << 20 else { throw HostFailure.busy }
            bytes += count
        }
    }

    func releasePartial(_ count: Int) {
        partialBytes.withLock { $0 -= count }
    }

    private func refusal(request: Int) -> Data? {
        ResponseLine.encode(.failure(HostFailure.busy), request: request, revision: 0)
    }
}
