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

    func stageChanged() {
        guard let stage else { return }
        if stage.isVisible != isVisible {
            isVisible = stage.isVisible
            if isVisible {
                refreshStatus()
                refreshView()
            } else {
                pausePolling()
                setTyping(false)
                if let lifted = gesture.cancel() { perform(lifted) }
            }
        }
        draw()
    }

    func pausePolling() {
        statusClock?.cancel()
        statusClock = nil
        statusTask?.cancel()
        statusTask = nil
        statusPending = false
        quitting = false
        refreshView()
    }

    private func reportStatusIssue(_ issue: PaneNotice?) {
        guard statusIssue != issue else { return }
        if notice == statusIssue { clearNotice() }
        statusIssue = issue
        if let issue { post(issue) } else { draw() }
    }

    func refreshStatus() {
        guard phase == .live, isVisible, let sim else { return }
        if statusTask != nil {
            statusPending = true
            return
        }
        statusClock?.cancel()
        statusClock = nil
        statusTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            self.statusPending = false
            let revision = self.buildRevision
            do {
                let status = try await sim.call(HostMethod.status)
                guard !Task.isCancelled else { return }
                let shown = self.summary
                self.summary?.apply(status: status)
                let engines = status["engines"].objectValue ?? [:]
                let issue = engines.first { $0.value["hint"].stringValue != nil }.map { engine, entry in
                    PaneNotice(message: "\(engine): \(entry["detail"].stringValue ?? "unavailable")", hint: entry["hint"].stringValue, tone: .error)
                }
                self.reportStatusIssue(issue)
                if revision == self.buildRevision, let apps = status["engines"]["apps"].objectValue {
                    let progress = apps["progress"]?["text"].stringValue.map { PaneNotice.info($0) }
                    if progress != self.buildProgress {
                        self.buildProgress = progress
                        if let progress {
                            if self.notice?.tone == .success { self.clearNotice() }
                            self.rex?.report(.working, progress.message)
                        }
                        self.draw()
                    }
                }
                if self.summary != shown { self.draw() }
                if self.quitting, !self.statusPending { self.confirmQuit() }
            } catch {
                guard !Task.isCancelled else { return }
                if self.quitting {
                    self.quitting = false
                    self.post(.failure(error))
                } else {
                    self.reportStatusIssue(.failure(error))
                }
            }
            self.statusTask = nil
            if self.statusPending {
                self.statusPending = false
                self.refreshStatus()
            } else {
                self.statusClock = Task { @MainActor in
                    try? await Task.sleep(for: Self.statusPeriod)
                    guard !Task.isCancelled else { return }
                    self.statusClock = nil
                    self.refreshStatus()
                    if self.mode == .services { self.loadServices() }
                }
            }
        }
    }

    private func buildNote(_ data: JSONValue, text: String, phase: String) {
        buildRevision += 1
        switch phase {
        case "failed":
            buildProgress = nil
            rex?.report(.error, text)
            post(PaneNotice(message: text, hint: data["hint"].stringValue, tone: .error))
        case "done":
            buildProgress = nil
            rex?.report(.idle, text)
            post(data["readiness"].stringValue == "ready" ? .success(text) : .info(text))
            refreshStatus()
        default:
            buildProgress = .info(text)
            if notice?.tone != .error { clearNotice() }
            rex?.report(.working, text)
            draw()
        }
    }

    private func hear(_ event: HostEvent) {
        let data = event.data
        var author: String { data["client_kind"].stringValue == ClientKind.mcp.rawValue ? "Agent" : data["client"].stringValue ?? "Remote" }
        switch event.name {
        case EventName.input:
            guard isVisible, mode == .screen, let x = data["x"].doubleValue, let y = data["y"].doubleValue else { return }
            cancelFocusCheck()
            showControl(author)
            stage?.showTouch(kind: data["kind"].stringValue ?? "touch", phase: data["phase"].stringValue, at: UnitPoint(x: x, y: y),
                             client: data["client"].stringValue ?? ClientKind.mcp.rawValue)
        case EventName.note:
            guard let text = data["text"].stringValue, !text.isEmpty else { return }
            if data["tool"].stringValue == "app_build_run", let phase = data["phase"].stringValue {
                if isVisible, data["client_kind"].stringValue == ClientKind.mcp.rawValue { showControl(author) }
                buildNote(data, text: text, phase: phase)
            } else if isVisible, controller != "You", notice?.tone != .error {
                showControl(author)
                post(.agent(text))
            }
        case EventName.services:
            summary?.apply(services: data)
            if isVisible, mode == .services {
                board.show(categories: data)
                if board.needsDaemons { loadServices() }
                draw()
            }
            refreshStatus()
        case EventName.engine:
            refreshStatus()
        case EventName.lease:
            if let clients = data["clients"].intValue { summary?.clients = clients }
            if quitting { refreshStatus() }
        case EventName.stopping:
            stopReason = data["reason"].stringValue
            loseHost()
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
        refreshStatus()
        refreshView()
    }

    func stopCalls() {
        inputs?.cancel()
        commands?.cancel()
        screenshotTask?.cancel()
        setTyping(false)
        pausePolling()
        _ = gesture.cancel()
    }

    private func loseHost() {
        guard phase == .live else { return }
        phase = .lost
        prompt = nil
        buildProgress = nil
        statusIssue = nil
        stopCalls()
    }

    private func waitForHost(_ sim: SimClient) async -> Bool {
        let reason = stopReason
        let why = Self.explain(reason)
        loseHost()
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
        pausePolling()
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
