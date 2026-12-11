import SimRexCore

struct StatusReporter: Sendable {
    private struct Shortcut {
        let key: String
        let engine: String
        let field: String?
    }

    private static let shortcuts = [
        Shortcut(key: "services", engine: "services", field: nil),
        Shortcut(key: "screen", engine: "display", field: "screen"),
        Shortcut(key: "log_cursor", engine: "logs", field: "cursor"),
    ]

    let engines: [any HostEngine]
    let roster: EngineRoster
    let limit: Duration

    func report(onto base: JSONValue) async -> JSONValue {
        let health = roster.snapshot()
        let statuses = await statuses(skipping: health.filter { $0.value.startFailure != nil || $0.value.startMilliseconds == nil }.keys)
        var report = base
        report["state"] = .string(Self.summary(of: health.values))
        report["engines"] = .object(Dictionary(uniqueKeysWithValues: health.map { name, entry in
            (name, describe(entry, status: statuses[name]))
        }))
        for shortcut in Self.shortcuts {
            guard let status = statuses[shortcut.engine], status.objectValue?.isEmpty == false else { continue }
            let value = shortcut.field.map { status[$0] } ?? status
            if !value.isNull { report[shortcut.key] = value }
        }
        return report
    }

    private func statuses(skipping failed: some Collection<String>) async -> [String: JSONValue] {
        let skipped = Set(failed)
        return await withTaskGroup(of: (String, JSONValue?).self) { group in
            for engine in engines where !skipped.contains(engine.name) {
                group.addTask { (engine.name, await Race.run(within: limit) { await engine.status() }) }
            }
            var statuses: [String: JSONValue] = [:]
            for await (name, status) in group {
                if let status { statuses[name] = status }
            }
            return statuses
        }
    }

    private static func summary(of engines: some Collection<EngineHealth>) -> String {
        let started = engines.filter { $0.startMilliseconds != nil }
        guard started.allSatisfy({ $0.state == .up }) else { return "degraded" }
        return started.count == engines.count ? "running" : EngineState.starting.rawValue
    }

    private func describe(_ health: EngineHealth, status: JSONValue?) -> JSONValue {
        guard let startMilliseconds = health.startMilliseconds else { return ["state": .string(EngineState.starting.rawValue)] }
        var described: JSONValue = ["state": .string(health.state.rawValue), "start_ms": JSONValue(startMilliseconds)]
        if !health.detail.isEmpty { described["detail"] = .string(health.detail) }
        guard health.startFailure == nil else {
            described["hint"] = .string(HostFailure.engineRestartHint)
            return described
        }
        guard let status else {
            described["detail"] = .string("status did not answer within \(limit.brief)")
            return described
        }
        return status.objectValue == nil ? described : described.merging(status)
    }
}
