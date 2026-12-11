import Foundation
import SimRexCore

struct Stillness: Sendable {
    static let window = Duration.milliseconds(150)

    let input: (any InputInjecting)?

    var quiet: Bool? {
        get async { await input?.lastFrameAge().map { $0 >= Self.window } }
    }

    func unchanged(since instant: ContinuousClock.Instant) async -> Bool {
        guard let age = await input?.lastFrameAge() else { return false }
        return age > instant.duration(to: .now)
    }

    func settle(acted: Bool, timeout: Duration, answers: () async -> Bool) async -> Settled? {
        guard let input, await input.lastFrameAge() != nil else { return nil }
        let entered = ContinuousClock.now
        let limit = entered.advanced(by: timeout)
        if acted, await !answers() { return .timeout }
        let earliest = acted ? entered.advanced(by: Self.window) : entered
        while true {
            guard let age = await input.lastFrameAge() else { return .unknown }
            let now = ContinuousClock.now
            let still = max(now.advanced(by: Self.window - age), earliest)
            if still <= now { return .quiet }
            guard still <= limit, (try? await Task.sleep(until: still, clock: .continuous)) != nil else { return .timeout }
        }
    }
}
