import SimRexCore

extension PaneCoordinator {
    private static let stayRequest: JSONValue = ["stay": true]

    func askToQuit() {
        guard !quitting, isVisible else { return }
        quitting = true
        setTyping(false)
        if let lifted = gesture.cancel() { perform(lifted) }
        post(.info("Checking for other clients…"))
        refreshStatus()
    }

    func confirmQuit() {
        quitting = false
        guard phase == .live, prompt == nil, let summary else { return }
        guard summary.clients <= 1 else { leave(code: 0, clearingResume: true) }
        clearNotice()
        prompt = QuitPrompt(policy: summary.policy)
        rex?.report(.blocked, "Quit \(summary.name): delete, keep or leave running?")
        draw()
    }

    func settle(_ answer: QuitPrompt.Answer) {
        prompt = nil
        switch answer {
        case .cancel:
            rex?.report(.idle, "\(name) ready")
            draw()
        case .choose(.background): leaveRunning()
        case .choose(.delete): retire(deleting: true)
        case .choose(.keep): retire(deleting: false)
        }
    }

    private func leaveRunning() {
        guard let sim, let summary else { leave(code: 0, clearingResume: true) }
        beginLeaving()
        showBanner(Banner(title: summary.name, line: "Leaving it running", started: .now))
        Task { @MainActor in
            let line: String
            do {
                line = Self.farewell(try await sim.call(HostMethod.renew, Self.stayRequest), name: summary.name)
            } catch {
                line = "Left running, but its host did not confirm: it is retired 2 minutes after this pane closes (\(ToolFailure(error).message))"
            }
            self.settleBanner(line: line)
            self.rex?.report(.done, line)
            try? await Task.sleep(for: Self.farewellHold)
            self.leave(code: 0, clearingResume: true)
        }
    }

    private func retire(deleting: Bool) {
        guard let summary else { leave(code: 0, clearingResume: true) }
        beginLeaving()
        let doing = deleting ? "Deleting, then checking that nothing is left behind" : "Shutting down and keeping its data"
        showBanner(Banner(title: summary.name, line: doing, started: .now))
        rex?.report(.working, "\(deleting ? "Deleting" : "Shutting down") \(summary.name)")
        Task { @MainActor in
            do {
                let arguments: JSONValue = ["sim": .string(summary.udid), "policy": deleting ? "delete" : "keep"]
                let result = try await self.dispatcher.call("sim_down", arguments: arguments, reason: nil)
                if deleting, let leftovers = result["leftovers"].arrayValue, !leftovers.isEmpty {
                    self.phase = .failed
                    let failure = ToolFailure("cleanup_incomplete", Self.audit(result), hint: "run `simrex gc` to collect remaining files")
                    self.rex?.report(.error, failure.message)
                    self.settleBanner(line: "Cleanup incomplete", notice: .failure(failure), keys: "q quit")
                    return
                }
                let line = deleting ? Self.audit(result) : "Shut down · data kept · `simrex attach \(summary.name)` boots it again"
                self.settleBanner(line: line)
                self.rex?.report(.done, line)
                try? await Task.sleep(for: Self.farewellHold)
                self.leave(code: 0, clearingResume: true)
            } catch {
                let failure = ToolFailure(error)
                self.phase = .failed
                self.rex?.report(.error, failure.message)
                self.settleBanner(line: deleting ? "Could not delete" : "Could not shut down", notice: .failure(failure), keys: "q quit")
            }
        }
    }

    private func beginLeaving() {
        phase = .leaving
        eventTask?.cancel()
        stopCalls()
        stage?.close()
        stage = nil
    }

    private static func farewell(_ lease: JSONValue, name: String) -> String {
        let minutes = Int((lease["idle_minutes"].doubleValue ?? 0).rounded())
        let window = minutes == 1 ? "1 idle minute" : "\(minutes) idle minutes"
        let fate = lease["policy"].stringValue == Policy.keep.rawValue ? "shut down with its data kept" : "deleted"
        return "Left running · \(fate) after \(window) with no client · `simrex attach \(name)` comes back to it"
    }

    private static func audit(_ result: JSONValue) -> String {
        let freed = ByteText.short(Int64(result["freed_bytes"].doubleValue ?? 0))
        let leftovers = result["leftovers"].arrayValue?.compactMap(\.stringValue) ?? []
        let noun = leftovers.count == 1 ? "leftover" : "leftovers"
        let found = leftovers.isEmpty ? "0 leftovers" : "\(leftovers.count) \(noun): \(leftovers.joined(separator: ", "))"
        return "\(result["already"].boolValue == true ? "Already deleted" : "Deleted") · freed \(freed) · \(found)"
    }
}
