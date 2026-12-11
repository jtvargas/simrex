import Foundation
import SimRexCore

struct CallerContext: ToolDispatching {
    private static let buildLocations = ["directory", "project", "workspace"]

    let dispatcher: any ToolDispatching
    let directory: String

    func call(_ name: String, arguments: JSONValue, reason: String?) async throws -> JSONValue {
        try await dispatcher.call(name, arguments: Self.completed(name, arguments, directory: directory), reason: reason)
    }

    static func completed(_ name: String, _ arguments: JSONValue, directory: String) -> JSONValue {
        guard arguments.isNull || arguments.objectValue != nil else { return arguments }
        var completed = arguments.isNull ? JSONValue.emptyObject : arguments
        switch name {
        case "app_build_run" where buildLocations.allSatisfy({ arguments[$0].isNull }):
            completed["directory"] = .string(directory)
        case "sim_up" where arguments["project"].isNull && arguments["name"].stringValue?.isEmpty == false:
            completed["project"] = .string(URL(fileURLWithPath: directory).resolvingSymlinksInPath().path)
        default:
            break
        }
        return completed
    }
}
