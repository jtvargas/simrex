struct FollowPace {
    enum Step: Equatable {
        case fast
        case idle
        case stopped

        var interval: Double? {
            switch self {
            case .fast: 1.0 / 60
            case .idle: 1.0 / 20
            case .stopped: nil
            }
        }

        var tolerance: Double { self == .idle ? 0.01 : 0 }
    }

    private static let linger = 0.5
    private static let idlePeriod = 0.2

    private var activeUntil = -Double.infinity
    private var followedAt = -Double.infinity

    mutating func poke(at time: Double) {
        activeUntil = time + Self.linger
    }

    func step(at time: Double, following: Bool, awaitingPointer: Bool) -> Step {
        if following { return time < activeUntil ? .fast : .idle }
        return awaitingPointer ? .idle : .stopped
    }

    mutating func followIsDue(at time: Double) -> Bool {
        guard time < activeUntil || time - followedAt >= Self.idlePeriod else { return false }
        followedAt = time
        return true
    }
}
