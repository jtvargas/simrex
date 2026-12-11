import SimRexCore
import Synchronization

struct ProgressBeat: Sendable {
    private final class Phase: Sendable {
        private let text = Mutex<String?>(nil)

        var current: String? { text.withLock { $0 } }

        func set(_ phase: String) {
            text.withLock { $0 = phase }
        }
    }

    private static let firstBeat = Duration.seconds(1)
    private static let interval = Duration.seconds(3)

    private let token: JSONValue?
    private let tool: String
    private let writer: LineWriter

    init(token: JSONValue, tool: String, writer: LineWriter) {
        switch token {
        case .string, .number: self.token = token
        default: self.token = nil
        }
        self.tool = tool
        self.writer = writer
    }

    func during(while wanted: @escaping @Sendable () -> Bool, _ work: @Sendable () async -> JSONValue) async -> JSONValue {
        guard let token else { return await work() }
        let phase = Phase()
        let (beats, beat) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        return await withTaskGroup(of: Void.self, returning: JSONValue.self) { group in
            group.addTask {
                var pause = Self.firstBeat
                while (try? await Task.sleep(for: pause)) != nil {
                    beat.yield()
                    pause = Self.interval
                }
            }
            group.addTask { await announce(token, on: beats, phase: phase, while: wanted) }
            let result = await ProgressScope.$report.withValue({ text in
                phase.set(text)
                beat.yield()
            }, operation: work)
            beat.finish()
            _ = await group.next()
            group.cancelAll()
            return result
        }
    }

    private func announce(_ token: JSONValue, on beats: AsyncStream<Void>, phase: Phase, while wanted: @Sendable () -> Bool) async {
        let started = ContinuousClock.now
        var sent = 0
        for await _ in beats where wanted() {
            sent += 1
            let elapsed = Int(started.duration(to: .now).seconds.rounded())
            writer.send([
                "jsonrpc": "2.0", "method": "notifications/progress",
                "params": ["progressToken": token, "progress": JSONValue(sent), "message": .string("\(phase.current ?? "\(tool) running") · \(elapsed) s")],
            ])
        }
    }
}
