import SimRexCore

extension PaneCoordinator {
    private static let quitKeys: Set<TerminalKey> = [.character("q"), .control("c")]

    func receive(_ events: [TerminalEvent]) {
        var typed: [TerminalKey] = []
        var changed = false
        for event in events {
            if case .kittySupported(let supported) = event {
                stage?.kittySupported(supported)
                continue
            }
            if typing.deferWhileFocusing(event) { continue }
            if case .key(let key) = event, isTyping, key != TypeModeMap.leaveKey {
                typed.append(key)
                continue
            }
            if !typed.isEmpty {
                type(typed)
                typed.removeAll(keepingCapacity: true)
            }
            if case .pointer(let report) = event {
                point(report)
                continue
            }
            changed = true
            switch event {
            case .key(let key): press(key)
            case .paste(let text): paste(text)
            case .focus(let focused):
                terminalFocused = focused
                if !focused {
                    cancelFocusCheck()
                    if let lifted = gesture.cancel() { perform(lifted) }
                }
                stage?.setFocused(focused)
                if focused, !isVisible {
                    rex?.refreshSoon { [weak stage] in stage?.place($0) }
                }
            case .resize(let size): resized(to: size)
            case .pointer, .kittySupported: break
            }
        }
        if !typed.isEmpty { type(typed) }
        if changed { draw() }
    }

    func setTyping(_ enabled: Bool) {
        cancelFocusCheck()
        typing.setManual(enabled)
    }

    func cancelFocusCheck() {
        focusTask?.cancel()
        focusTask = nil
        typing.cancelTap()
    }

    private func checkFocus(after tap: Int) {
        guard typing.tap == tap, let sim else { return }
        focusTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            var focused = try? await sim.call("ui_describe", ["max_elements": 1])["text_focused"].boolValue
            if !Task.isCancelled, focused != true, self.typing.hasInput {
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled else { return }
                focused = try? await sim.call("ui_describe", ["max_elements": 1])["text_focused"].boolValue
            }
            guard !Task.isCancelled, self.phase == .live, self.mode == .screen, self.prompt == nil else { return }
            self.focusTask = nil
            let pending = self.typing.confirm(focused, after: tap)
            if !pending.isEmpty {
                if self.isTyping || (focused == false && pending.count == 1) {
                    self.receive(pending)
                } else {
                    self.post(.info("Text not sent", hint: "focus a field or press i for type mode"))
                }
            }
            self.draw()
        }
    }

    func perform(_ action: PointerGesture.Action) {
        switch action {
        case .touch(let phase, let point):
            stage?.showTouch(kind: "touch", phase: phase.rawValue, at: point, client: "pane")
            let arguments: JSONValue = ["phase": .string(phase.rawValue), "x": .number(point.x), "y": .number(point.y)]
            if let tap = typing.tap, phase != .move {
                inputs?.submit(HostMethod.inputTouch, arguments) { [weak self] outcome in
                    guard let self else { return }
                    switch outcome {
                    case .success:
                        if phase == .up { self.checkFocus(after: tap) }
                    case .failure(let failure):
                        if self.typing.tap == tap { self.cancelFocusCheck() }
                        self.post(.failure(failure))
                    }
                }
            } else {
                inputs?.submit(HostMethod.inputTouch, arguments, merges: phase == .move)
            }
        case .pinch(let phase, let first, let second):
            inputs?.submit(HostMethod.inputPinch, ["phase": .string(phase.rawValue), "x1": .number(first.x), "y1": .number(first.y),
                                                   "x2": .number(second.x), "y2": .number(second.y)], merges: phase == .move)
        case .scroll(let point, let lines):
            inputs?.submit(HostMethod.inputScroll, ["x": .number(point.x), "y": .number(point.y), "lines": .number(lines)])
        }
    }

    private var isTyping: Bool {
        typing.active && mode == .screen && phase == .live && prompt == nil
    }

    private func press(_ key: TerminalKey) {
        cancelFocusCheck()
        if quitting {
            if key == .escape {
                quitting = false
                clearNotice()
            }
            return
        }
        if let prompt {
            if let answer = prompt.answer(to: key) { settle(answer) }
            return
        }
        switch phase {
        case .starting:
            if Self.quitKeys.contains(key) { leave(code: 0, clearingResume: true) }
        case .failed:
            if Self.quitKeys.contains(key) || key == .escape { leave(code: 1, clearingResume: true) }
        case .lost:
            if Self.quitKeys.contains(key) { leave(code: 0, clearingResume: true) }
        case .leaving:
            break
        case .live:
            showControl("You")
            if Self.quitKeys.contains(key) { askToQuit() } else { pressLive(key) }
        }
    }

    private func pressLive(_ key: TerminalKey) {
        switch mode {
        case .screen: pressOnScreen(key)
        case .services: pressInServices(key)
        case .logs: pressInLogs(key)
        case .help:
            switch key {
            case .up: scrollHelp(by: -1)
            case .down: scrollHelp(by: 1)
            case .pageUp: scrollHelp(pages: -1)
            case .pageDown: scrollHelp(pages: 1)
            default: show(.screen)
            }
        case .banner: break
        }
    }

    private func pressOnScreen(_ key: TerminalKey) {
        switch key {
        case TypeModeMap.leaveKey:
            setTyping(false)
            clearNotice()
        case .character("h"): pressButton(.home)
        case .character("k"): pressButton(.lock)
        case .character("r"): rotate()
        case .character("s"): takeScreenshot(.desktop)
        case .character("S"): takeScreenshot(.clipboard)
        case .character("d"): set(controls.flipAppearance())
        case .character("+"), .character("="): stepTextSize(by: 1)
        case .character("-"): stepTextSize(by: -1)
        case .character("i"):
            setTyping(true)
            clearNotice()
        case .character("v"): show(.services)
        case .character("l"): show(.logs)
        case .character("?"): show(.help)
        default: break
        }
    }

    private func takeScreenshot(_ destination: PaneScreenshot.Destination) {
        guard screenshotTask == nil, let sim else { return }
        post(.info("Taking screenshot…"))
        screenshotTask = Task { @MainActor in
            defer { self.screenshotTask = nil }
            let result: PaneNotice
            do {
                result = try await PaneScreenshot.capture(from: sim, to: destination)
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, self.mode == .screen, !self.quitting, self.prompt == nil else { return }
            self.post(result)
        }
    }

    private func paste(_ text: String) {
        guard !text.isEmpty else { return }
        guard isTyping else {
            if phase == .live, mode == .screen { post(.info("Pasted text was not sent", hint: "press i for type mode, then paste again")) }
            return
        }
        cancelFocusCheck()
        showControl("You")
        post(.info("Pasting…"))
        inputs?.submit(HostMethod.inputText, ["text": .string(text), "paste": true]) { [weak self] outcome in
            switch outcome {
            case .success: self?.post(.success("Paste sent"), for: .seconds(1))
            case .failure(let failure): self?.post(.failure(failure))
            }
        }
    }

    private func type(_ keys: [TerminalKey]) {
        cancelFocusCheck()
        showControl("You")
        for stroke in TypeModeMap.keystrokes(for: keys) {
            switch stroke {
            case .text(let text):
                inputs?.submit(HostMethod.inputText, ["text": .string(text)])
            case .usage(let usage):
                key(usage, down: true)
                key(usage, down: false)
            case .chord(let modifier, let usage):
                key(modifier, down: true)
                key(usage, down: true)
                key(usage, down: false)
                key(modifier, down: false)
            }
        }
    }

    private func key(_ usage: UInt32, down: Bool) {
        inputs?.submit(HostMethod.inputKey, ["usage": JSONValue(Int(usage)), "down": .bool(down)])
    }

    private func point(_ report: PointerReport) {
        guard let stage else { return }
        stage.pointerSeen(report)
        guard phase == .live, mode == .screen, isVisible, prompt == nil, !quitting else { return }
        let place = stage.locate(report)
        guard let action = gesture.handle(report.kind, option: report.option, inside: place.inside, nearest: place.nearest) else { return }
        showControl("You")
        switch action {
        case .touch(.down, _):
            cancelFocusCheck()
            typing.beginTap()
        case .touch(.up, _) where report.kind == .release && place.inside != nil:
            break
        default:
            cancelFocusCheck()
        }
        perform(action)
    }

    private func pressButton(_ button: HardwareButton) {
        post(.info("Pressing \(button.rawValue)…"), for: .seconds(1))
        commands?.submit(HostMethod.inputButton, ["button": .string(button.rawValue)])
    }

    private func rotate() {
        post(.info("Rotating…"), for: .seconds(2))
        let landscape = heldLandscape ?? (stage.map { $0.orientation != .portrait } ?? false)
        heldLandscape = !landscape
        let turned = landscape ? DeviceOrientation.portrait : .landscapeLeft
        commands?.submit(HostMethod.inputRotate, ["orientation": .string(turned.rawValue)]) { [weak self] outcome in
            switch outcome {
            case .success(let result): if let note = result["note"].stringValue { self?.post(.info(note)) }
            case .failure(let failure): self?.post(.failure(failure))
            }
        }
    }

    private func stepTextSize(by offset: Int) {
        guard let change = controls.stepTextSize(by: offset) else {
            post(.info(offset > 0 ? "Text is already at the largest size" : "Text is already at the smallest size"))
            return
        }
        set(change)
    }

    private func set(_ change: JSONValue) {
        post(.info(change["appearance"].isNull ? "Changing text size…" : "Changing appearance…"))
        commands?.submit("device_set", change) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .success(let result): self.post(.info(self.controls.confirm(result)))
            case .failure(let failure): self.post(.failure(failure))
            }
        }
    }
}
