import Foundation
import SimRexCore

struct SharedCacheSample: Sendable {
    let dirtyBytes: Int64

    var suspected: Bool { dirtyBytes > 16 * 1_048_576 }
}

struct SharedCacheProbe: Sendable {
    static let settleSeconds: TimeInterval = 30

    let runner: any CommandRunning

    func sample(pid: pid_t) async -> SharedCacheSample? {
        let command = Command("/usr/bin/footprint", ["-p", String(pid), "--format", "bytes"])
        guard let output = try? await runner.run(command, deadline: .after(.seconds(10))), output.succeeded else { return nil }

        // Even in byte mode, footprint prints a separate B after each size.
        var sample: SharedCacheSample?
        for line in output.text.split(whereSeparator: \.isNewline) where line.contains("__DATA_CONST") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.last == "__DATA_CONST" else { continue }
            guard sample == nil, fields.count == 8,
                  fields[1] == "B", fields[3] == "B", fields[5] == "B",
                  let dirty = Int64(fields[0]), dirty >= 0,
                  UInt64(fields[2]) != nil, UInt64(fields[4]) != nil, UInt64(fields[6]) != nil else { return nil }
            sample = SharedCacheSample(dirtyBytes: dirty)
        }
        return sample
    }
}

struct SharedCacheMonitor: Sendable {
    private var lastAttempt: (pid: pid_t, started: Date, retryAt: Date)?
    private(set) var sample: SharedCacheSample?

    mutating func needsSample(for process: SimProcessTree.Member?, now: Date) -> Bool {
        guard let process, now.timeIntervalSince(process.started) >= SharedCacheProbe.settleSeconds else {
            self = Self()
            return false
        }
        if let lastAttempt, lastAttempt.pid == process.pid, lastAttempt.started == process.started, now < lastAttempt.retryAt {
            return false
        }
        self = Self()
        return true
    }

    mutating func record(_ sample: SharedCacheSample?, for process: SimProcessTree.Member, now: Date) {
        self.sample = sample
        lastAttempt = (process.pid, process.started, now.addingTimeInterval(sample == nil ? 5 : 60))
    }
}
