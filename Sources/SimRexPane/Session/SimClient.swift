import Foundation
import SimRexCore
import SimRexHost

enum PaneTarget: Equatable {
    case attach(JSONValue)
    case start(JSONValue)

    init(_ options: PaneOptions, listing: JSONValue) throws {
        var arguments = options.up.objectValue == nil ? JSONValue.emptyObject : options.up
        guard let handle = options.sim, !handle.isEmpty else {
            self = .start(arguments)
            return
        }
        let byID = UUID(uuidString: handle) != nil
        guard let existing = listing["sims"].arrayValue?.first(where: {
            byID ? $0["sim"].stringValue?.caseInsensitiveCompare(handle) == .orderedSame : $0["name"].stringValue == handle
        }) else {
            if byID {
                throw ToolFailure(SimRexError.notFound("").code, "simulator \(handle) no longer exists",
                                  hint: "run `simrex list` to see what exists, or `simrex attach <name>` to start a new one")
            }
            arguments["name"] = .string(handle)
            self = .start(arguments)
            return
        }
        guard existing["phase"].stringValue != SimPhase.deleting.rawValue else {
            throw ToolFailure("sim_deleting", "\(handle) is being deleted", hint: "run `simrex list` to choose another simulator")
        }
        if existing["state"].stringValue == "booted", existing["phase"].stringValue == SimPhase.leased.rawValue,
           arguments.objectValue?.keys.allSatisfy({ $0 == "name" || $0 == "project" }) == true {
            self = .attach(existing)
        } else {
            arguments["name"] = existing["sim"]
            arguments["project"] = existing["project"]
            self = .start(arguments)
        }
    }
}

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
    private var drainTask: Task<Void, Never>?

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

    func cancel() {
        drainTask?.cancel()
        drainTask = nil
        waiting.removeAll()
    }

    private func drain() {
        guard drainTask == nil else { return }
        drainTask = Task { @MainActor in
            while !Task.isCancelled, !waiting.isEmpty {
                let call = waiting.removeFirst()
                do {
                    let result = try await client.call(call.tool, call.arguments)
                    guard !Task.isCancelled else { return }
                    call.completion?(.success(result))
                } catch {
                    guard !Task.isCancelled else { return }
                    let failure = ToolFailure(error)
                    if let completion = call.completion { completion(.failure(failure)) } else { onFailure(failure) }
                }
            }
            if !Task.isCancelled { drainTask = nil }
        }
    }
}
