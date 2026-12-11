import SimRexCore

struct ToolLanes {
    enum Lane: Sendable {
        case concurrent
        case serial
        case input
    }

    private var tickets: [Lane: [Int]] = [:]

    static func lane(for method: String) -> Lane {
        if method.hasPrefix("input_") { return .input }
        return ToolCatalog.spec(method)?.readOnly == true ? .concurrent : .serial
    }

    mutating func canStart(_ ticket: Int, on lane: Lane) -> Bool {
        guard lane != .concurrent else { return true }
        tickets[lane, default: []].append(ticket)
        return tickets[lane]?.first == ticket
    }

    mutating func removePending(_ ticket: Int, on lane: Lane) {
        guard lane != .concurrent, tickets[lane]?.first != ticket, let index = tickets[lane]?.firstIndex(of: ticket) else { return }
        tickets[lane]?.remove(at: index)
    }

    mutating func advance(_ lane: Lane) -> Int? {
        tickets[lane]?.removeFirst()
        return tickets[lane]?.first
    }
}
