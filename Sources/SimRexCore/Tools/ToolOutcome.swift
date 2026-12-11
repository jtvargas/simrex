public enum ToolOutcome {
    public static func failure(_ tool: String, in result: JSONValue) -> ToolFailure? {
        switch tool {
        case "sim_down":
            guard let paths = result["leftovers"].arrayValue, !paths.isEmpty else { return nil }
            return ToolFailure("cleanup_incomplete", "The audit found \(paths.count) remaining paths", hint: "run simrex gc and review leftovers before removing files")
        case "services_require", "services_doctor", "services_enable", "services_disable":
            guard result["ok"] == false || result["not_started"].arrayValue?.isEmpty == false else { return nil }
            return ToolFailure("services_incomplete", "Some requested services are unavailable", hint: result["hint"].stringValue ?? "check services_status with detail daemons")
        case "app_launch", "app_build_run":
            guard let readiness = result["readiness"].stringValue, readiness != "ready" else { return nil }
            return ToolFailure("app_\(readiness)", "App readiness: \(readiness)", hint: result["hint"].stringValue ?? (readiness == "exited" ? "check logs_crashes before launching again" : "call ui_wait for an element in the expected app before acting"))
        default: return nil
        }
    }
}

extension ToolFailure {
    public var json: JSONValue {
        var value: JSONValue = ["code": .string(code), "message": .string(message), "retryable": .bool(retryable)]
        if let hint { value["hint"] = .string(hint) }
        return value
    }
}
