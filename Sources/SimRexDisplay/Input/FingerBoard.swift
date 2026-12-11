import CoreGraphics
import SimRexCore

struct FingerBoard {
    struct Finger {
        var point: CGPoint
        let edge: UInt32
        let owner: ClientInfo
        var seen: ContinuousClock.Instant
    }

    enum Contact: Equatable {
        case one(TouchPhase, CGPoint, edge: UInt32)
        case two(CGPoint, CGPoint)
    }

    private(set) var fingers: [Int: Finger] = [:]

    var isEmpty: Bool { fingers.isEmpty }

    func finger(of client: Int) -> Finger? { fingers[client] }

    mutating func apply(_ phase: TouchPhase, at point: CGPoint, edge: UInt32, by client: ClientInfo, now: ContinuousClock.Instant) -> Contact? {
        let held = fingers[client.id]
        let tag = held?.edge ?? edge
        var effective = phase
        switch phase {
        case .up:
            guard held != nil else { return nil }
            fingers[client.id] = nil
        case .down, .move:
            if held == nil { effective = .down }
            fingers[client.id] = Finger(point: point, edge: tag, owner: client, seen: now)
        }
        guard let other = fingers.filter({ $0.key != client.id }).min(by: { $0.key < $1.key }) else {
            return .one(effective, point, edge: tag)
        }
        if phase == .up { return .one(.move, other.value.point, edge: 0) }
        return other.key < client.id ? .two(other.value.point, point) : .two(point, other.value.point)
    }

    func silent(since limit: ContinuousClock.Instant) -> [Finger] {
        fingers.values.filter { $0.seen <= limit }
    }
}
