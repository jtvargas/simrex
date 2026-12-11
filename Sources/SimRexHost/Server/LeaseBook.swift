import Foundation
import SimRexCore

struct LeaseBook {
    private var holders: [Int: ClientKind] = [:]
    private var ledgerWindow: Duration
    private var ledgerPolicy: Policy
    private var chosenWindow: Duration?
    private var chosenPolicy: Policy?
    private var lastActivity = ContinuousClock.now
    private var paneLeftLast = false
    private var staying: Set<Int> = []
    private let paneWindow: Duration

    init(record: SimRecord, paneWindow: Duration) {
        ledgerWindow = .seconds(record.idleSeconds)
        ledgerPolicy = record.policy
        self.paneWindow = paneWindow
    }

    var count: Int { holders.count }
    var policy: Policy { chosenPolicy ?? ledgerPolicy }
    var window: Duration { chosenWindow ?? ledgerWindow }

    var idleDeadline: ContinuousClock.Instant? {
        guard holders.isEmpty else { return nil }
        return lastActivity.advanced(by: paneLeftLast ? min(paneWindow, window) : window)
    }

    var summary: JSONValue {
        let deadline = idleDeadline.map { Date().addingTimeInterval(ContinuousClock.now.duration(to: $0).seconds) }
        return ["clients": JSONValue(count), "idle_deadline": JSONValue(deadline?.formatted(.iso8601))]
    }

    mutating func join(_ client: Int, kind: ClientKind) {
        holders[client] = kind
    }

    mutating func leave(_ client: Int) -> Bool {
        guard let kind = holders.removeValue(forKey: client) else { return false }
        lastActivity = .now
        let stays = staying.remove(client) != nil
        if holders.isEmpty { paneLeftLast = kind == .pane && !stays }
        return true
    }

    mutating func stay(_ client: Int, _ stays: Bool) {
        if stays { staying.insert(client) } else { staying.remove(client) }
    }

    mutating func noteActivity(at instant: ContinuousClock.Instant = .now) {
        lastActivity = max(lastActivity, instant)
    }

    mutating func adopt(_ record: SimRecord) {
        ledgerWindow = .seconds(record.idleSeconds)
        ledgerPolicy = record.policy
        noteActivity(at: ContinuousClock.now - .seconds(max(0, Date().timeIntervalSince(record.lastUsedAt))))
    }

    mutating func choose(window: Duration?, policy: Policy?) {
        chosenWindow = window ?? chosenWindow
        chosenPolicy = policy ?? chosenPolicy
    }
}
