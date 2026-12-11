import SimRexCore

extension PaneCoordinator {
    private static let retryPause = Duration.seconds(1)
    private static let requestedStopGrace = 3
    private static let requestedReason = "requested"

    func listen() {
        guard let sim else { return }
        eventTask?.cancel()
        eventTask = Task { @MainActor in
            while !Task.isCancelled {
                if let events = try? await sim.events() {
                    self.resumeLive()
                    for await event in events { self.hear(event) }
                }
                guard !Task.isCancelled, self.phase == .live || self.phase == .lost else { return }
                guard await self.waitForHost(sim) else { return }
            }
        }
    }

    func pollStatus() {
        statusTask?.cancel()
        statusTask = Task { @MainActor in
            while !Task.isCancelled {
                await self.refreshStatus()
                try? await Task.sleep(for: Self.statusPeriod)
            }
        }
    }

    func refreshStatus() async {
        guard phase == .live, let sim, let status = try? await sim.call(HostMethod.status), phase == .live else { return }
        let shown = summary
        summary?.apply(status: status)
        fitStage()
        if summary != shown { draw() }
    }

    private func hear(_ event: HostEvent) {
        let data = event.data
        switch event.name {
        case EventName.input:
            guard let x = data["x"].doubleValue, let y = data["y"].doubleValue else { return }
            stage?.showTouch(kind: data["kind"].stringValue ?? "touch", phase: data["phase"].stringValue, at: UnitPoint(x: x, y: y),
                             client: data["client"].stringValue ?? ClientKind.mcp.rawValue)
        case EventName.note:
            guard let text = data["text"].stringValue, !text.isEmpty else { return }
            let author = data["client_kind"].stringValue == ClientKind.mcp.rawValue ? "agent" : data["client"].stringValue ?? "agent"
            post(.agent("\(author) · \(text)"))
        case EventName.services:
            summary?.apply(services: data)
            board.show(categories: data)
            if mode == .services, board.needsDaemons { loadDaemons() }
            Task { @MainActor in await self.refreshStatus() }
            draw()
        case EventName.engine:
            Task { @MainActor in await self.refreshStatus() }
        case EventName.lease:
            if let clients = data["clients"].intValue { summary?.clients = clients }
        case EventName.stopping:
            stopReason = data["reason"].stringValue
            phase = .lost
        default:
            break
        }
    }

    private func resumeLive() {
        guard phase == .lost else { return }
        phase = .live
        stopReason = nil
        rex?.report(.idle, "\(name) ready")
        post(.success("Reconnected to the simulator host"))
        pollStatus()
        if mode == .logs { followLogs() }
        if mode == .services { loadServices() }
    }

    private func waitForHost(_ sim: SimClient) async -> Bool {
        let reason = stopReason
        let why = Self.explain(reason)
        phase = .lost
        prompt = nil
        typeMode = false
        statusTask?.cancel()
        logsTask?.cancel()
        if let lifted = gesture.cancel() { perform(lifted) }
        rex?.report(.error, "Lost the host of \(name): \(why)")
        pin(PaneNotice(message: "Lost the simulator host: \(why)", hint: "reconnecting as soon as it is back · q quits", tone: .error))
        var grace = reason == Self.requestedReason ? Self.requestedStopGrace : 0
        var wasShutDown = false
        while phase == .lost, !Task.isCancelled {
            try? await Task.sleep(for: Self.retryPause)
            guard phase == .lost, !Task.isCancelled else { return false }
            switch await sim.whereabouts() {
            case .gone:
                await sayFarewell("Simulator \(name) is gone: \(why)")
                return false
            case .shutDown:
                if !wasShutDown {
                    wasShutDown = true
                    stage?.stopScreen()
                    pin(PaneNotice(message: "\(name) is shut down: \(why)", hint: "`simrex up \(name)` or sim_up boots it and this pane reconnects · q quits", tone: .error))
                }
            case .booted:
                if grace > 0 {
                    grace -= 1
                } else {
                    if wasShutDown { stage?.showScreen(udid: sim.udid, deviceSetPath: home.deviceSet.path) }
                    return true
                }
            case .unknown:
                break
            }
        }
        return false
    }

    private func sayFarewell(_ line: String) async {
        phase = .leaving
        statusTask?.cancel()
        stage?.close()
        stage = nil
        showBanner(Banner(title: name, line: line))
        rex?.report(.done, line)
        try? await Task.sleep(for: Self.farewellHold)
        leave(code: 0, clearingResume: true)
    }

    private static func explain(_ reason: String?) -> String {
        switch reason {
        case "requested": "it was stopped on request (sim_down or host_stop)"
        case "idle": "it was idle past its window"
        case "simulator_shutdown": "the simulator was shut down"
        case "signal": "the host process was signalled"
        case let other?: "the host stopped (\(other))"
        case nil: "the connection closed without a reason"
        }
    }
}
