import SimRexCore

struct PointerGesture {
    enum Action: Equatable, Sendable {
        case touch(TouchPhase, UnitPoint)
        case pinch(TouchPhase, UnitPoint, UnitPoint)
        case scroll(UnitPoint, lines: Double)
    }

    private enum Held {
        case finger(UnitPoint)
        case pinch(UnitPoint)
    }

    private var held: Held?

    mutating func handle(_ kind: PointerReport.Kind, option: Bool, inside: UnitPoint?, nearest: UnitPoint?) -> Action? {
        switch kind {
        case .press:
            guard held == nil else { return move(to: inside ?? nearest) }
            guard let point = inside else { return nil }
            held = option ? .pinch(point) : .finger(point)
            return action(.down, at: point)
        case .drag:
            return move(to: inside ?? nearest)
        case .release:
            return lift(at: inside ?? nearest)
        case .hover:
            return lift(at: nil)
        case .wheel(let lines):
            guard held == nil, let point = inside else { return nil }
            return .scroll(point, lines: Double(lines))
        }
    }

    mutating func cancel() -> Action? {
        lift(at: nil)
    }

    private mutating func move(to point: UnitPoint?) -> Action? {
        guard let held, let point else { return nil }
        switch held {
        case .finger: self.held = .finger(point)
        case .pinch: self.held = .pinch(point)
        }
        return action(.move, at: point)
    }

    private mutating func lift(at point: UnitPoint?) -> Action? {
        guard let held else { return nil }
        let last: UnitPoint
        switch held {
        case .finger(let point), .pinch(let point): last = point
        }
        let lifted = action(.up, at: point ?? last)
        self.held = nil
        return lifted
    }

    private func action(_ phase: TouchPhase, at point: UnitPoint) -> Action? {
        switch held {
        case .finger: .touch(phase, point)
        case .pinch: .pinch(phase, point, UnitPoint(x: 1 - point.x, y: 1 - point.y))
        case nil: nil
        }
    }
}
