import Foundation
import SimRexCore

struct RequestBoard {
    struct Entry {
        let client: Int
        let request: Int
        let lane: ToolLanes.Lane
        let gate: Gate?
        let paneInput: HumanControl.Input?
        let agentMutation: Bool
        let revision: Int
        let job: ToolJob
    }

    private var entries: [Int: Entry] = [:]
    private var lastTicket = 0

    mutating func ticket() -> Int {
        lastTicket += 1
        return lastTicket
    }

    var hasPaneInput: Bool { entries.values.contains { $0.paneInput != nil } }

    func yieldToHuman() {
        for entry in entries.values where entry.agentMutation { entry.job.yieldToHuman() }
    }

    subscript(ticket: Int) -> Entry? { entries[ticket] }

    mutating func track(_ entry: Entry, as ticket: Int) {
        entries[ticket] = entry
    }

    mutating func close(_ ticket: Int) -> Entry? {
        entries.removeValue(forKey: ticket)
    }

    func cancel(client: Int, request: Int) -> Bool {
        guard let entry = entries.values.first(where: { $0.client == client && $0.request == request }) else { return false }
        entry.job.cancel()
        return true
    }

    func abandon(client: Int) {
        for entry in entries.values where entry.client == client { entry.job.abandon() }
    }

    mutating func abandonAll() {
        for entry in entries.values { entry.job.abandon() }
        entries = [:]
    }
}

enum ResponseLine {
    static func encode(_ outcome: ToolJob.Outcome, request: Int, revision: Int) -> Data? {
        let response: WireResponse
        switch outcome {
        case .success(let result): response = WireResponse(id: request, result: result, revision: revision)
        case .failure(let failure): response = WireResponse(id: request, error: failure, revision: revision)
        }
        guard let line = try? WireFrame.response(response).line() else { return refusal(HostFailure.unencodable("the result"), request, revision) }
        return line.count > LineFramer.maximumLineBytes ? refusal(HostFailure.oversized(line.count), request, revision) : line
    }

    private static func refusal(_ failure: ToolFailure, _ request: Int, _ revision: Int) -> Data? {
        try? WireFrame.response(WireResponse(id: request, error: failure, revision: revision)).line()
    }
}
