import SimRexCore

struct PaneNotice: Equatable, Sendable {
    enum Tone: Equatable, Sendable {
        case info
        case success
        case error
        case agent
    }

    var message: String
    var hint: String?
    var tone: Tone

    static func failure(_ error: any Error) -> PaneNotice {
        let failure = ToolFailure(error)
        return PaneNotice(message: failure.message, hint: failure.hint, tone: .error)
    }

    static func info(_ message: String, hint: String? = nil) -> PaneNotice {
        PaneNotice(message: message, hint: hint, tone: .info)
    }

    static func success(_ message: String) -> PaneNotice {
        PaneNotice(message: message, hint: nil, tone: .success)
    }

    static func agent(_ message: String) -> PaneNotice {
        PaneNotice(message: message, hint: nil, tone: .agent)
    }

    var style: TextStyle {
        switch tone {
        case .info: .plain
        case .success: .success
        case .error: .error
        case .agent: .accent
        }
    }
}

struct Banner: Equatable, Sendable {
    var title: String
    var line: String
    var started: ContinuousClock.Instant?
    var notice: PaneNotice?
    var keys = ""
}
