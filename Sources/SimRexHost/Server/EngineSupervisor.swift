import SimRexCore

struct EngineSupervisor: Sendable {
    private enum StartOutcome: Sendable {
        case started
        case failed(String)
    }

    let engines: [any HostEngine]
    let roster: EngineRoster
    let readiness: EngineReadiness
    let events: any EventSink
    let startLimit: Duration
    let stopLimit: Duration

    func startAll() async {
        await withTaskGroup(of: Void.self) { group in
            for engine in engines {
                group.addTask { await start(engine) }
            }
        }
    }

    func stopAll() async {
        await withTaskGroup(of: Void.self) { group in
            for engine in engines {
                group.addTask { _ = await Race.run(within: stopLimit) { await engine.stop() } }
            }
        }
    }

    private func start(_ engine: any HostEngine) async {
        let began = ContinuousClock.now
        let outcome = await Race.run(within: startLimit) { () -> StartOutcome in
            do {
                try await engine.start()
                return .started
            } catch {
                return .failed(ToolFailure(error).message)
            }
        }
        guard !Task.isCancelled else { return }
        let took = began.duration(to: .now)
        switch outcome {
        case .started:
            if let health = roster.markStarted(engine.name, after: took) { announce(engine.name, health) }
        case .failed(let reason):
            fail(engine.name, reason, after: took)
        case nil:
            fail(engine.name, "start did not finish within \(startLimit.brief)", after: took)
        }
        readiness.settle(engine.name)
    }

    private func fail(_ name: String, _ reason: String, after duration: Duration) {
        roster.markFailed(name, reason: reason, after: duration)
        announce(name, EngineHealth(state: .down, detail: reason))
    }

    private func announce(_ name: String, _ health: EngineHealth) {
        events.publish(HostEvent(EventName.engine, [
            "engine": .string(name), "state": .string(health.state.rawValue), "rung": health.rung, "detail": .string(health.detail),
        ]))
    }
}
