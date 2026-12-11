import SimRexCore
import SimRexHost

struct SimClient: Sendable {
    enum Whereabouts: Equatable, Sendable {
        case booted
        case shutDown
        case gone
        case unknown
    }

    private static let deletingPhase = SimPhase.deleting.rawValue
    private static let bootedState = "booted"

    let dispatcher: ToolDispatcher
    let udid: String

    func call(_ tool: String, _ arguments: JSONValue = .emptyObject) async throws -> JSONValue {
        try await dispatcher.call(tool, arguments: arguments.merging(["sim": .string(udid)]), reason: nil)
    }

    func events() async throws -> AsyncStream<HostEvent> {
        try await dispatcher.events(for: udid)
    }

    func whereabouts() async -> Whereabouts {
        guard let listing = try? await dispatcher.call("sim_list", arguments: .emptyObject, reason: nil),
              let known = listing["sims"].arrayValue else { return .unknown }
        guard let mine = known.first(where: { $0["sim"].stringValue == udid }), mine["phase"].stringValue != Self.deletingPhase else { return .gone }
        return mine["state"].stringValue == Self.bootedState ? .booted : .shutDown
    }
}

@MainActor
final class OrderedCalls {
    typealias Completion = @MainActor (Result<JSONValue, ToolFailure>) -> Void

    private struct Call {
        let tool: String
        let arguments: JSONValue
        let merges: Bool
        let completion: Completion?
    }

    private let client: SimClient
    private let onFailure: @MainActor (ToolFailure) -> Void
    private var waiting: [Call] = []
    private var isDraining = false

    init(client: SimClient, onFailure: @escaping @MainActor (ToolFailure) -> Void) {
        self.client = client
        self.onFailure = onFailure
    }

    func submit(_ tool: String, _ arguments: JSONValue, merges: Bool = false, completion: Completion? = nil) {
        let call = Call(tool: tool, arguments: arguments, merges: merges, completion: completion)
        if merges, let last = waiting.last, last.merges, last.tool == tool {
            waiting[waiting.count - 1] = call
        } else {
            waiting.append(call)
        }
        drain()
    }

    private func drain() {
        guard !isDraining else { return }
        isDraining = true
        Task { @MainActor in
            while !waiting.isEmpty {
                let call = waiting.removeFirst()
                do {
                    let result = try await client.call(call.tool, call.arguments)
                    call.completion?(.success(result))
                } catch {
                    let failure = ToolFailure(error)
                    if let completion = call.completion { completion(.failure(failure)) } else { onFailure(failure) }
                }
            }
            isDraining = false
        }
    }
}
