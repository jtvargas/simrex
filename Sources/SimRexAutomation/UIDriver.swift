import Foundation
import SimRexCore
import Synchronization

final class ScreenCache: Sendable {
    private struct Entry {
        let geometry: ScreenGeometry
        let stored: ContinuousClock.Instant
    }

    private static let lifetime = Duration.seconds(5)
    private let entry = Mutex<Entry?>(nil)

    var fresh: ScreenGeometry? {
        entry.withLock { entry in
            guard let entry, entry.stored.duration(to: .now) < Self.lifetime else { return nil }
            return entry.geometry
        }
    }

    func store(_ geometry: ScreenGeometry) {
        entry.withLock { $0 = Entry(geometry: geometry, stored: .now) }
    }
}

struct TapOutcome: Sendable {
    let by: String
    let element: LocatedElement?
    let settled: Settled
}

struct LocatedElement: Sendable {
    let frame: ElementFrame
    let type: String
    let identifier: String?
    let label: String?
    let value: String?

    func text(for key: MatchKey) -> String? {
        switch key {
        case .id: identifier
        case .label: label
        case .value: value
        }
    }
}

struct ResolvedElement: Sendable {
    let element: LocatedElement
    let pressable: Bool
}

struct UIDriver: Sendable {
    static let settleLimit = Duration.milliseconds(1500)
    private static let displayTapHold = 60
    private static let longestKeyedText = 100
    private static let nearbyLimit = 20
    private static let nearbyLength = 80
    private static let movingPause = Duration.milliseconds(100)
    private static let readinessPatience = Duration.seconds(10)
    private static let readinessPause = Duration.milliseconds(200)
    private static let waitHeadroom = Duration.milliseconds(100)
    private static let waitOverrun = Duration.milliseconds(100)
    private static let shortestWait = Duration.milliseconds(50)
    private static let seenBudget = Duration.milliseconds(100)
    private static let overlayBudget = Duration.milliseconds(300)
    private static let overlayLine = 0.1
    private static let waitSlice = Duration.milliseconds(500)

    let ladder: BackendLadder
    let input: (any InputInjecting)?
    let events: any EventSink
    let screens: ScreenCache

    var stillness: Stillness { Stillness(input: input) }

    func document(_ data: Data) throws -> AccessibilityDocument {
        let document = try AccessibilityDocument.parse(data)
        if let geometry = document.geometry { screens.store(geometry) }
        return document
    }

    func patiently<T>(_ deadline: Deadline, _ read: () async throws -> T) async throws -> T {
        let started = ContinuousClock.now
        let limit = started.advanced(by: deadline.allowance(for: Self.readinessPatience))
        while true {
            do { return try await read() } catch let failure as ToolFailure {
                guard AutomationFailure.isNotReady(failure) else { throw failure }
                guard ContinuousClock.now < limit else { throw AutomationFailure.stillNotReady(failure, after: started.duration(to: .now)) }
            }
            try await Task.sleep(for: Self.readinessPause)
        }
    }

    func geometry(on backend: any AutomationBackend, deadline: Deadline) async throws -> ScreenGeometry {
        if let known = screens.fresh { return known }
        let tree = try await patiently(deadline) { try await backend.tree(TreeQuery(), deadline: deadline) }
        guard let geometry = try document(tree).geometry else {
            throw ToolFailure("automation_failed", "idb_companion did not report the screen size", hint: "retry; if it persists check sim_status", retryable: true)
        }
        return geometry
    }

    func locate(_ marker: Marker, timeout: Duration, forText: Bool = false, on backend: any AutomationBackend, deadline: Deadline) async throws -> ResolvedElement {
        if let resolved = try await resolve(marker, forText: forText, on: backend, deadline: deadline) { return resolved }
        guard timeout > .zero else { throw AutomationFailure.missing(marker) }
        switch try await awaitElement(marker, timeout: timeout, on: backend, deadline: deadline) {
        case .found:
            guard let resolved = try await resolve(marker, forText: forText, on: backend, deadline: deadline) else { throw AutomationFailure.missing(marker) }
            return resolved
        case .timedOut(let seen):
            if let resolved = try await resolve(marker, forText: forText, on: backend, deadline: deadline) { return resolved }
            let nearby = Self.nearby(seen)
            let suffix = nearby.isEmpty ? "" : "; on screen: " + nearby.joined(separator: ", ")
            throw AutomationFailure.elementNotFound("no element whose \(marker.key.rawValue) contains \"\(marker.text)\" appeared within \(timeout.milliseconds) ms\(suffix)")
        }
    }

    func resolve(_ marker: Marker, forText: Bool = false, on backend: any AutomationBackend, deadline: Deadline) async throws -> ResolvedElement? {
        let query = TreeQuery(interactableOnly: false, match: marker.text, matchKey: marker.key, deep: true)
        let matches = try document(try await patiently(deadline) { try await backend.tree(query, deadline: deadline) }).candidates(for: marker)
        guard !matches.isEmpty else {
            guard let overlay = await hit(on: backend, deadline: deadline)?.located, overlay.text(for: marker.key)?.contains(marker.text) == true else { return nil }
            return ResolvedElement(element: overlay, pressable: false)
        }
        let screen = try await geometry(on: backend, deadline: deadline)
        var pool = matches
        let preferences: [(ElementCandidate) -> Bool] = [{ $0.exact }, { !forText || $0.editable }, { $0.control }, { screen.contains($0.element.frame.center) }]
        for preferred in preferences {
            let narrowed = pool.filter(preferred)
            if !narrowed.isEmpty { pool = narrowed }
        }
        guard pool.count == 1 || pool.allSatisfy({ $0.element.frame == pool[0].element.frame }) else {
            throw AutomationFailure.ambiguous(marker, pool.map(\.element))
        }
        return ResolvedElement(element: pool[0].element, pressable: pool[0].leading)
    }

    func hit(on backend: any AutomationBackend, deadline: Deadline) async -> HitElement? {
        guard let screen = try? await geometry(on: backend, deadline: deadline) else { return nil }
        let line = ScreenPoint(x: screen.width / 2, y: screen.height * Self.overlayLine)
        guard let data = try? await backend.hit(line, deadline: deadline.sooner(of: Self.overlayBudget)) else { return nil }
        return try? JSONDecoder().decode(HitElement.self, from: data)
    }

    func awaitElement(_ marker: Marker, timeout: Duration, on backend: any AutomationBackend, deadline: Deadline) async throws -> ElementWait {
        let end = ContinuousClock.now + max(timeout - Self.waitHeadroom, Self.shortestWait)
        var seen: [String] = []
        while true {
            if await covers(marker, on: backend, deadline: deadline) { return .found }
            let left = end - ContinuousClock.now
            guard left > .zero else { break }
            let slice = min(max(left, Self.shortestWait), Self.waitSlice)
            do {
                let outcome = try await patiently(deadline) { try await backend.waitForElement(marker, timeout: slice, deadline: deadline.sooner(of: slice + Self.waitOverrun)) }
                guard case .timedOut(let labels) = outcome else { return .found }
                seen = labels
            } catch SimRexError.timedOut where !deadline.expired {
                seen = []
            }
        }
        if seen.isEmpty {
            let tree = try? await backend.tree(TreeQuery(interactableOnly: false), deadline: .after(Self.seenBudget))
            seen = tree.flatMap { try? AccessibilityDocument.parse($0) }?.labels ?? []
        }
        return .timedOut(seen: seen)
    }

    private func covers(_ marker: Marker, on backend: any AutomationBackend, deadline: Deadline) async -> Bool {
        await hit(on: backend, deadline: deadline)?.located?.text(for: marker.key)?.contains(marker.text) == true
    }

    func tap(_ target: ElementTarget, hold: Duration, timeout: Duration, forText: Bool = false, by client: ClientInfo,
             on backend: any AutomationBackend, deadline: Deadline) async throws -> TapOutcome {
        switch target {
        case .point(let point):
            let screen = try await geometry(on: backend, deadline: deadline)
            guard screen.contains(point) else { throw AutomationFailure.outsideScreen(point, screen) }
            let mark = backend.quietMark()
            try await touch(point, hold: hold, by: client, on: backend, deadline: deadline)
            return TapOutcome(by: "point", element: nil, settled: await settle(after: mark, on: backend))
        case .marker(let marker):
            var resolved = try await locate(marker, timeout: timeout, forText: forText, on: backend, deadline: deadline)
            let mark = backend.quietMark()
            if hold == .zero, resolved.pressable {
                do {
                    let moved = try await untilStill(patience: timeout, by: client, on: backend) { try await backend.press(marker, deadline: deadline) }
                    if moved, let again = try? await resolve(marker, forText: forText, on: backend, deadline: deadline) { resolved = again }
                    announceTap(at: resolved.element.frame.center, by: client)
                    return TapOutcome(by: marker.key.rawValue, element: resolved.element, settled: await settle(after: mark, on: backend))
                } catch let failure as ToolFailure where failure.code == AutomationFailure.elementMovingCode {}
            }
            let center = resolved.element.frame.center
            guard try await geometry(on: backend, deadline: deadline).contains(center) else { throw AutomationFailure.offScreen(marker, at: center) }
            let shown = try await touch(center, hold: hold, by: client, on: backend, deadline: deadline)
            if !shown { announceTap(at: center, by: client) }
            return TapOutcome(by: marker.key.rawValue, element: resolved.element, settled: await settle(after: mark, on: backend))
        }
    }

    func settle(after mark: QuietMark?, acted: Bool = true, timeout: Duration = settleLimit, on backend: any AutomationBackend) async -> Settled {
        let limit = Deadline.after(timeout)
        let observed = await stillness.settle(acted: acted, timeout: timeout) { await Self.answers(backend, by: limit) }
        if let observed { return observed }
        return await backend.settle(after: mark, timeout: timeout)
    }

    @discardableResult
    func untilStill(patience: Duration, by client: ClientInfo, on backend: any AutomationBackend, _ action: () async throws -> Void) async throws -> Bool {
        let limit = ContinuousClock.now.advanced(by: min(patience, Self.settleLimit))
        var moved = false
        while true {
            do {
                try await sendToCompanion(by: client, action)
                return moved
            } catch let failure as ToolFailure {
                guard failure.code == AutomationFailure.elementMovingCode, ContinuousClock.now < limit else { throw failure }
            }
            moved = true
            try await Task.sleep(for: Self.movingPause)
            _ = await settle(after: nil, acted: false, timeout: max(ContinuousClock.now.duration(to: limit), .zero), on: backend)
        }
    }

    @discardableResult
    func touch(_ point: ScreenPoint, hold: Duration, by client: ClientInfo, on backend: any AutomationBackend, deadline: Deadline) async throws -> Bool {
        if let input {
            let at = try await geometry(on: backend, deadline: deadline).unit(point)
            let held = hold > .zero ? hold.milliseconds : Self.displayTapHold
            if try await Self.throughDisplay({ try await input.tap(at: at, holdMilliseconds: held, by: client) }) { return true }
        }
        try await perform(.tap(point, hold: hold), by: client, on: backend, deadline: deadline)
        return false
    }

    func swipe(from start: ScreenPoint, to end: ScreenPoint, duration: Duration, by client: ClientInfo,
               on backend: any AutomationBackend, deadline: Deadline) async throws -> ScreenPoint {
        let screen = try await geometry(on: backend, deadline: deadline)
        guard screen.contains(start) else { throw AutomationFailure.outsideScreen(start, screen) }
        let landing = screen.clamped(end)
        if let input, try await Self.throughDisplay({
            try await input.swipe(from: screen.unit(start), to: screen.unit(landing), durationMilliseconds: duration.milliseconds, by: client)
        }) { return landing }
        try await perform(.swipe(from: start, to: landing, duration: duration), by: client, on: backend, deadline: deadline)
        return landing
    }

    func type(_ text: String, by client: ClientInfo, on backend: any AutomationBackend, deadline: Deadline) async throws {
        if let input, text.count <= Self.longestKeyedText, try await Self.throughDisplay({ try await input.type(text, by: client) }) { return }
        try await perform(.text(text), by: client, on: backend, deadline: deadline)
    }

    func key(_ usage: UInt32, by client: ClientInfo, on backend: any AutomationBackend, deadline: Deadline) async throws {
        if let input, try await Self.throughDisplay({ try await input.key(usage: usage, down: true, by: client) }) {
            do { try await input.key(usage: usage, down: false, by: client) }
            catch { throw Self.inputFailure(error) }
        } else {
            try await perform(.key(usage), by: client, on: backend, deadline: deadline)
        }
    }

    func perform(_ gesture: Gesture, by client: ClientInfo, on backend: any AutomationBackend, deadline: Deadline) async throws {
        try await sendToCompanion(by: client) { try await backend.perform(gesture, deadline: deadline) }
    }

    private func sendToCompanion(by client: ClientInfo, _ send: () async throws -> Void) async throws {
        try await (input as? any AutomationInputChecking)?.checkAutomationInput(by: client)
        try Task.checkCancellation()
        do { try await send() }
        catch let failure as ToolFailure where failure.code == "automation_failed" || failure.code == "app_went_away" || failure.code == AutomationFailure.notRespondingCode {
            throw AutomationFailure.outcomeUnknown(failure.message)
        }
    }

    static func throughDisplay(_ send: () async throws -> Void) async throws -> Bool {
        try Task.checkCancellation()
        do {
            try await send()
            return true
        } catch let failure as ToolFailure where failure.code == "display_unavailable" {
            return false
        } catch {
            throw Self.inputFailure(error)
        }
    }

    private static func inputFailure(_ error: any Error) -> any Error {
        if error is CancellationError { return error }
        let failure = ToolFailure(error)
        switch failure.code {
        case "human_control", "outcome_unknown", "paste_failed": return failure
        default: return AutomationFailure.outcomeUnknown(failure.message)
        }
    }

    static func nearby(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var kept: [String] = []
        for value in values where !value.isEmpty && seen.insert(value).inserted {
            kept.append(value.count > nearbyLength ? String(value.prefix(nearbyLength - 1)) + "…" : value)
            if kept.count == nearbyLimit { break }
        }
        return kept
    }

    func read(_ marker: Marker, on backend: any AutomationBackend, deadline: Deadline) async throws -> LocatedElement {
        let found = try await patiently(deadline) { try await backend.element(marker, deadline: deadline) }
        guard let node = try document(found).elements.first, let frame = node.frame else {
            throw AutomationFailure.elementNotFound("the element whose \(marker.key.rawValue) contains \"\(marker.text)\" has no frame")
        }
        return LocatedElement(frame: frame, type: node.type ?? "Other", identifier: node.identifier, label: node.label, value: node.value?.text)
    }

    private static func answers(_ backend: any AutomationBackend, by limit: Deadline) async -> Bool {
        do {
            _ = try await backend.tree(TreeQuery(), deadline: limit)
            return true
        } catch SimRexError.timedOut {
            return false
        } catch let failure as ToolFailure {
            return failure.code != AutomationFailure.notRespondingCode
        } catch {
            return true
        }
    }

    private func announceTap(at point: ScreenPoint, by client: ClientInfo) {
        guard let unit = screens.fresh?.unit(point) else { return }
        events.publish(HostEvent(EventName.input, [
            "kind": "tap", "x": .number(unit.x), "y": .number(unit.y),
            "client": .string(client.name), "client_kind": .string(client.kind.rawValue),
        ], origin: client.id))
    }
}

struct Selector: Sendable {
    let id: String?
    let label: String?
    let value: String?

    func marker() throws -> Marker? {
        let given = [(MatchKey.id, id), (.label, label), (.value, value)].compactMap { key, text -> Marker? in
            guard let text, !text.isEmpty else { return nil }
            return Marker(text: text, key: key)
        }
        guard given.count <= 1 else {
            throw AutomationFailure.invalid("give only one of id, label or value", hint: "prefer id; ui_describe lists the ids and labels on screen")
        }
        return given.first
    }

    func target(x: Double?, y: Double?) throws -> ElementTarget? {
        if let marker = try marker() { return .marker(marker) }
        switch (x, y) {
        case let (x?, y?): return .point(ScreenPoint(x: x, y: y))
        case (nil, nil): return nil
        default: throw AutomationFailure.invalid("x and y must be given together", hint: "pass both x and y in screen points, or a selector")
        }
    }
}

extension Deadline {
    func allowance(for wanted: Duration, reserve: Duration = .seconds(2)) -> Duration {
        min(max(wanted, .zero), max(remaining - reserve, .zero))
    }
}
