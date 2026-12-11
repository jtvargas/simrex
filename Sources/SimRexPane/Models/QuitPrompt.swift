import SimRexCore

struct QuitPrompt: Equatable, Sendable {
    enum Choice: Equatable, Sendable {
        case delete
        case keep
        case background
    }

    enum Answer: Equatable, Sendable {
        case choose(Choice)
        case cancel
    }

    let preferred: Choice

    init(policy: Policy) {
        preferred = policy == .keep ? .keep : .delete
    }

    func answer(to key: TerminalKey) -> Answer? {
        switch key {
        case .character("d"): .choose(.delete)
        case .character("k"): .choose(.keep)
        case .character("b"): .choose(.background)
        case .enter: .choose(preferred)
        case .escape: .cancel
        default: nil
        }
    }
}
