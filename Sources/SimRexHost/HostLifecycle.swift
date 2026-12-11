import SimRexCore

public protocol HostLifecycle: Sendable {
    func currentRecord(udid: String) async -> SimRecord?
    func touch(udid: String) async
    func retire(udid: String, policy: Policy, generation: String?, deadline: Deadline) async
    func refillSpare(like record: SimRecord) async
    func isSimulatorBooted(udid: String) async -> Bool
}
