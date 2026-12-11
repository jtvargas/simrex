import SimRexCore

struct MethodTable: Sendable {
    struct Route: Sendable {
        let engine: String
        let handler: ToolHandler
    }

    static let hostMethods = [HostMethod.status, HostMethod.stop, HostMethod.renew, HostMethod.note, HostMethod.cancel, HostMethod.settle]

    private let routes: [String: Route]

    init(engines: [any HostEngine]) {
        var routes: [String: Route] = [:]
        for engine in engines {
            for (method, handler) in engine.handlers() where routes[method] == nil {
                routes[method] = Route(engine: engine.name, handler: handler)
            }
        }
        self.routes = routes
    }

    var names: [String] { Self.hostMethods + routes.keys }

    subscript(method: String) -> Route? { routes[method] }
}
