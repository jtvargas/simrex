import Foundation
import SimRexCore
import Synchronization

struct Ticker: Sendable {
    private final class Phase: Sendable {
        private let text = Mutex<String?>(nil)

        var current: String? { text.withLock { $0 } }

        func set(_ phase: String) {
            text.withLock { $0 = phase }
        }
    }

    private static let quietPeriod = Duration.milliseconds(150)
    private static let clearLine = "\r\u{1B}[K"

    private let task: Task<Void, Never>?
    private let phase: Phase

    static func during<Value>(_ label: String?, _ work: () async throws -> Value) async throws -> Value {
        let ticker = start(label)
        guard ticker.task != nil else { return try await work() }
        do {
            let value = try await ProgressScope.$report.withValue({ ticker.phase.set($0) }) { try await work() }
            await ticker.stop()
            return value
        } catch {
            await ticker.stop()
            throw error
        }
    }

    static func interject(_ text: String) {
        StandardError.line((isatty(STDERR_FILENO) == 1 ? clearLine : "") + text)
    }

    private static func start(_ label: String?) -> Ticker {
        let phase = Phase()
        guard let label, isatty(STDERR_FILENO) == 1 else { return Ticker(task: nil, phase: phase) }
        return Ticker(task: Task {
            let started = ContinuousClock.now
            guard (try? await Task.sleep(for: quietPeriod)) != nil else { return }
            while !Task.isCancelled {
                let doing = phase.current.map { "\(label) · \($0)" } ?? label
                StandardError.write("\(clearLine)\(doing) … \(Int(started.duration(to: .now).seconds)) s")
                try? await Task.sleep(for: .seconds(1))
            }
            StandardError.write(clearLine)
        }, phase: phase)
    }

    private func stop() async {
        task?.cancel()
        await task?.value
    }
}
