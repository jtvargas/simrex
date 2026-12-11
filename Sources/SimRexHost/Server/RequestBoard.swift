import Foundation
import SimRexCore

struct RequestBoard {
    struct Entry {
        let client: Int
        let request: Int
        let mutates: Bool
        let revision: Int
        let job: ToolJob
    }

    private var entries: [Int: Entry] = [:]
    private var open: [Int: Int] = [:]
    private var lastTicket = 0

    mutating func ticket() -> Int {
        lastTicket += 1
        return lastTicket
    }

    func inFlight(of client: Int) -> Int {
        open[client] ?? 0
    }

    mutating func track(_ entry: Entry, as ticket: Int) {
        entries[ticket] = entry
        open[entry.client, default: 0] += 1
    }

    mutating func close(_ ticket: Int) -> Entry? {
        guard let entry = entries.removeValue(forKey: ticket) else { return nil }
        open[entry.client] = open[entry.client].flatMap { $0 > 1 ? $0 - 1 : nil }
        return entry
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
        open = [:]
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
