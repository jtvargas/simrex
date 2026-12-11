import Foundation
import SimRexCore

struct LaunchSettle: Sendable {
    private static let window = Duration.milliseconds(150)
    private static let reaction = Duration.milliseconds(300)
    private static let limit = Duration.seconds(10)
    private static let glance = Duration.milliseconds(20)
    private static let probeBudget = Duration.seconds(1)
    private static let probePause = Duration.milliseconds(100)

    let input: (any InputInjecting)?
    let frontmost: (any FrontmostReporting)?

    func wait(for pid: Int, expectingChange: Bool, deadline: Deadline) async -> Bool? {
        let end = ContinuousClock.now.advanced(by: min(Self.limit, deadline.remaining))
        switch await arrival(of: pid, until: end) {
        case .some(false): return false
        case .some(true): return await stillness(expectingChange: false, until: end)
        case .none: return await stillness(expectingChange: expectingChange, until: end)
        }
    }

    private func arrival(of pid: Int, until end: ContinuousClock.Instant) async -> Bool? {
        guard let frontmost else { return nil }
        while true {
            let left = ContinuousClock.now.duration(to: end)
            guard left > .zero else { return false }
            switch await frontmost.frontmostApp(deadline: .after(min(left, Self.probeBudget))) {
            case .app(let seen) where seen == pid: return true
            case .unknown: return nil
            case .app, .none: break
            }
            guard (try? await Task.sleep(for: Self.probePause)) != nil else { return nil }
        }
    }

    private func stillness(expectingChange: Bool, until end: ContinuousClock.Instant) async -> Bool? {
        guard let input, await input.lastFrameAge() != nil else { return nil }
        let entered = ContinuousClock.now
        var changed = !expectingChange
        while true {
            guard let age = await input.lastFrameAge() else { return nil }
            let now = ContinuousClock.now
            if age < entered.duration(to: now) { changed = true }
            let still = changed ? max(now.advanced(by: Self.window - age), entered.advanced(by: Self.reaction)) : now.advanced(by: Self.glance)
            if changed, still <= now { return true }
            guard still <= end, (try? await Task.sleep(until: still, clock: .continuous)) != nil else { return false }
        }
    }
}
