import ArgumentParser
import SimRexCore

struct ServicesCommand: ToolCommand {
    enum Action: String, ExpressibleByArgument, CaseIterable {
        case status
        case on
        case off
        case require
        case doctor
    }

    enum Detail: String, ExpressibleByArgument, CaseIterable {
        case categories
        case features
        case daemons
    }

    static let configuration = CommandConfiguration(
        commandName: "services",
        abstract: "See and switch Apple background services while the simulator runs.",
        discussion: "status shows disabled, enabled, loaded and running services. For on and off, qualify shared names: feature:icloud switches iCloud sync; category:icloud switches the entire category. require starts and checks features; doctor checks without changing anything. Both prefer features for unqualified names.")

    @Argument(help: "Simulator name or UDID.")
    var sim: String

    @Argument(help: "status, on, off, require or doctor.")
    var action: Action = .status

    @Argument(help: "Features (push, feature:icloud), categories (store, category:icloud), or launchd labels (com.apple.apsd).")
    var ids: [String] = []

    @Option(help: "How much status shows: categories, features or daemons.")
    var detail: Detail?

    @Flag(help: "Also save the change to the simulator's profile so it survives a reboot.")
    var persist = false

    @OptionGroup var reason: ReasonOption

    @OptionGroup var output: OutputOptions

    var waiting: String? { action == .status || action == .doctor ? nil : "switching services of \(sim)" }

    func request() -> ToolRequest {
        let saved: JSONValue? = persist ? true : nil
        switch action {
        case .status:
            return ToolRequest("services_status", .fields(["sim": .string(sim), "detail": detail.map { .string($0.rawValue) }]))
        case .on, .off:
            let labels = ids.filter { $0.contains(".") }
            let features = ids.filter { !$0.contains(".") }
            return ToolRequest(action == .on ? "services_enable" : "services_disable",
                               .fields(["sim": .string(sim), "features": JSONValue(features), "labels": JSONValue(labels), "persist": saved]), reason: reason.reason)
        case .require:
            return ToolRequest("services_require", .fields(["sim": .string(sim), "features": JSONValue(ids), "persist": saved]), reason: reason.reason)
        case .doctor:
            return ToolRequest("services_doctor", ["sim": .string(sim), "features": JSONValue(ids)])
        }
    }

    func text(_ result: JSONValue) -> String {
        switch action {
        case .status: ServicesFormat.status(result, sim: sim)
        case .on, .off: ServicesFormat.toggled(result, sim: sim, turnedOn: action == .on)
        case .require: ServicesFormat.required(result, sim: sim)
        case .doctor: ServicesFormat.doctor(result, sim: sim)
        }
    }
}
