import Foundation
import SimRexCore

public func makeServicesEngine(_ context: SimContext) throws -> any HostEngine {
    ServicesEngine(controller: ServiceController(context: context, catalog: try ServiceCatalog.load()))
}

struct ServicesEngine: HostEngine {
    let name = "services"
    let controller: ServiceController

    func start() async throws {
        try await controller.start()
    }

    func stop() async {}

    func status() async -> JSONValue {
        await controller.status()
    }

    func handlers() -> [String: ToolHandler] {
        let controller = controller
        return [
            "services_status": { call in
                try await controller.describe(try call.decode(StatusParams.self).level(), deadline: call.deadline)
            },
            "services_enable": { call in
                let params = try call.decode(ToggleParams.self)
                return try await controller.enable(ids: params.features ?? [], labels: params.labels ?? [], persist: params.persist ?? false, deadline: call.deadline)
            },
            "services_disable": { call in
                let params = try call.decode(ToggleParams.self)
                return try await controller.disable(ids: params.features ?? [], labels: params.labels ?? [], persist: params.persist ?? false, deadline: call.deadline)
            },
            "services_require": { call in
                let params = try call.decode(ToggleParams.self)
                return try await controller.require(ids: params.features ?? [], persist: params.persist ?? false, deadline: call.deadline)
            },
            "services_doctor": { call in
                try await controller.doctor(ids: try call.decode(ToggleParams.self).features ?? [], deadline: call.deadline)
            },
            Self.adoptMethod: { call in
                try await controller.adopt(call.arguments["profile"], deadline: call.deadline)
            },
        ]
    }

    static let adoptMethod = "services_adopt"

    private struct StatusParams: Decodable {
        var detail: String?

        func level() throws -> ServiceDetail {
            guard let detail else { return .categories }
            guard let level = ServiceDetail(rawValue: detail) else {
                throw ToolFailure("invalid", "'\(detail)' is not a level of detail for services_status",
                                  hint: "use one of: \(ServiceDetail.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return level
        }
    }

    private struct ToggleParams: Decodable {
        var features: [String]?
        var labels: [String]?
        var persist: Bool?
    }
}
