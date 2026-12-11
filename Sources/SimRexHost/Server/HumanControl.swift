import SimRexCore

struct HumanControl {
    enum Contact: Hashable {
        case touch
        case pinch
        case scroll
        case key(UInt32)
    }

    enum Input {
        case press(Contact)
        case release(Contact)
        case momentary

        init(_ request: WireRequest) {
            switch request.method {
            case HostMethod.inputTouch, HostMethod.inputPinch:
                let contact: Contact = request.method == HostMethod.inputTouch ? .touch : .pinch
                self = request.params["phase"] == "up" ? .release(contact) : .press(contact)
            case HostMethod.inputKey:
                guard let usage = request.params["usage"].doubleValue.flatMap(UInt32.init(exactly:)) else { self = .momentary; return }
                self = request.params["down"] == true ? .press(.key(usage)) : .release(.key(usage))
            case HostMethod.inputScroll: self = .press(.scroll)
            default: self = .momentary
            }
        }
    }

    private var contacts: [Int: [Contact: ContinuousClock.Instant]] = [:]

    var active: Bool {
        let now = ContinuousClock.now
        return contacts.values.contains { $0.values.contains { $0 > now } }
    }

    mutating func applied(_ input: Input, by client: Int) {
        switch input {
        case .press(let contact):
            let now = ContinuousClock.now
            for (key, expiry) in contacts[client] ?? [:] where expiry <= now { contacts[client]?[key] = nil }
            contacts[client, default: [:]][contact] = now + (contact == .scroll ? .milliseconds(150) : .seconds(8))
        case .release(let contact):
            contacts[client]?[contact] = nil
            if contacts[client]?.isEmpty == true { contacts[client] = nil }
        case .momentary: break
        }
    }

    mutating func disconnected(_ client: Int) {
        contacts[client] = nil
    }
}
