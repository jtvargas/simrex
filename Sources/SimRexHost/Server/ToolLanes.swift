import SimRexCore

final class SerialLane: Sendable {
    private struct Turn: Sendable {
        let job: ToolJob
        let gate: Gate?
    }

    private let intake: AsyncStream<Turn>.Continuation
    private let worker: Task<Void, Never>

    init() {
        let (turns, intake) = AsyncStream.makeStream(of: Turn.self)
        self.intake = intake
        worker = Task {
            for await turn in turns {
                await turn.gate?.passage()
                await turn.job.run()
            }
        }
    }

    func enqueue(_ job: ToolJob, after gate: Gate?) {
        intake.yield(Turn(job: job, gate: gate))
    }

    func close() {
        intake.finish()
        worker.cancel()
    }
}

struct ToolLanes: Sendable {
    enum Lane: Sendable {
        case concurrent
        case serial
        case input
    }

    private static let inputPrefix = "input_"

    private let serial = SerialLane()
    private let input = SerialLane()

    static func lane(for method: String) -> Lane {
        if method.hasPrefix(inputPrefix) { return .input }
        return ToolCatalog.spec(method)?.readOnly == true ? .concurrent : .serial
    }

    func dispatch(_ job: ToolJob, on lane: Lane, after gate: Gate?) {
        switch lane {
        case .concurrent:
            Task {
                await gate?.passage()
                await job.run()
            }
        case .serial: serial.enqueue(job, after: gate)
        case .input: input.enqueue(job, after: gate)
        }
    }

    func close() {
        serial.close()
        input.close()
    }
}
