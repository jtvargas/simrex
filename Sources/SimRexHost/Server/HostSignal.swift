import SimRexCore

enum StopReason: String, Sendable {
    case requested
    case idle
    case simulatorShutdown = "simulator_shutdown"
    case signal
}

enum HostSignal: Sendable {
    typealias Post = @Sendable (HostSignal) -> Void

    case accepted(HostIngress.Connection)
    case frame(Int, WireFrame, HostIngress.Permit)
    case laneReady(ToolLanes.Lane)
    case closed(Int)
    case finished(Int, ToolJob.Outcome)
    case engineChanged
    case enginesSettled
    case idleElapsed(Int)
    case ledger(SimRecord)
    case stop(StopReason)
}
