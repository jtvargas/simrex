import CoreGraphics
import SimRexCore

final class FingerBoard {
    enum Contact: Equatable, Sendable {
        case one(CGPoint, edge: UInt32)
        case two(CGPoint, CGPoint)
    }

    enum Kind { case touch, wheel, pinch, tap, swipe }

    let kind: Kind
    let owner: ClientInfo
    var contact: Contact
    var seen = ContinuousClock.now
    var work: Task<Void, any Error>?
    var interruptedByHuman = false

    init(kind: Kind, owner: ClientInfo, contact: Contact) {
        self.kind = kind
        self.owner = owner
        self.contact = contact
    }

    var liftDeadline: ContinuousClock.Instant? {
        switch kind {
        case .wheel: seen + .milliseconds(120)
        case .touch, .pinch: seen + .seconds(8)
        case .tap, .swipe: nil
        }
    }

    static var humanControl: ToolFailure {
        ToolFailure("human_control", "a person took control of the simulator",
                    hint: "wait for them to finish, then read the screen with ui_describe before acting again", retryable: true)
    }
}
