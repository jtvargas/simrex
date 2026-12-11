import Foundation

public struct Deadline: Sendable {
    public let instant: ContinuousClock.Instant

    public init(instant: ContinuousClock.Instant) {
        self.instant = instant
    }

    public static func after(_ duration: Duration) -> Deadline {
        Deadline(instant: ContinuousClock.now.advanced(by: duration))
    }

    public var remaining: Duration {
        max(.zero, ContinuousClock.now.duration(to: instant))
    }

    public var expired: Bool {
        ContinuousClock.now >= instant
    }

    public func check(_ operation: @autoclosure () -> String) throws {
        if expired { throw SimRexError.timedOut(operation()) }
    }

    public func sooner(of duration: Duration) -> Deadline {
        let candidate = Deadline.after(duration)
        return candidate.instant < instant ? candidate : self
    }
}

extension Duration {
    public var seconds: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    public var milliseconds: Int {
        Int((seconds * 1000).rounded())
    }
}
