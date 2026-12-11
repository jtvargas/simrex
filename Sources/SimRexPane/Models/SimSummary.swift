import Foundation
import SimRexCore

struct SimSummary: Equatable, Sendable {
    private static let topRungs: [String: Set<String>] = ["display": ["simulatorkit"], "automation": ["grpc"], "logs": ["stream"], "services": ["store"]]
    private static let downState = "down"
    private static let upState = "up"

    var udid: String
    var name: String
    var device = ""
    var os = ""
    var policy = Policy.ephemeral
    var clients = 1
    var profile: String?
    var profileEdited = false
    var disabled: Int?
    var managed: Int?
    var processes: Int?
    var bytes: Int64?
    var lagging: [String] = []
    var logFocus: [String] = []

    init(udid: String, name: String) {
        self.udid = udid
        self.name = name
    }

    init?(up result: JSONValue) {
        guard let udid = result["sim"].stringValue else { return nil }
        self.init(udid: udid, name: result["name"].stringValue ?? udid)
        device = result["device"].stringValue ?? ""
        os = result["os"].stringValue ?? ""
        policy = result["policy"].stringValue.flatMap(Policy.init(rawValue:)) ?? .ephemeral
        apply(services: result["services"])
    }

    mutating func apply(status: JSONValue) {
        name = status["name"].stringValue ?? name
        policy = status["policy"].stringValue.flatMap(Policy.init(rawValue:)) ?? policy
        clients = status["clients"].intValue ?? clients
        apply(services: status["services"])
        let engines = status["engines"].objectValue ?? [:]
        logFocus = engines["apps"]?["log_focus"].arrayValue?.compactMap(\.stringValue) ?? logFocus
        lagging = engines.keys.sorted().compactMap { engine in
            Self.lag(of: engine, engines[engine] ?? .null, profile: profile)
        }
    }

    mutating func apply(services: JSONValue) {
        guard services.objectValue != nil else { return }
        profile = services["profile"].stringValue ?? profile
        profileEdited = services["profile_edited"].boolValue ?? profileEdited
        disabled = services["disabled"].intValue ?? disabled
        managed = services["managed"].intValue ?? managed
        processes = services["processes"].intValue ?? processes
        bytes = services["bytes"].doubleValue.map { Int64($0) } ?? bytes
    }

    func caption(fitting width: Int) -> String {
        let label = profile.map { profileEdited ? "\($0), edited" : $0 }
        let services = label.map { name in disabled.flatMap { off in managed.map { "\(name) \(off)/\($0) off" } } ?? name }
        let size = bytes.map { " " + ByteText.short($0) } ?? ""
        let load = processes.map { (long: "\($0) processes\(size)", short: "\($0) proc\(size)", shortest: "\($0) proc") }
        let shapes: [[String?]] = [
            [name, device, os, services, load?.long],
            [name, device, services, load?.long],
            [name, services, load?.long],
            [name, services, load?.short],
            [name, services, load?.shortest],
            [name, profile, load?.shortest],
            [name, profile],
            [name],
        ]
        let captions = shapes.map { ($0.compactMap { $0 }.filter { !$0.isEmpty } + lagging).joined(separator: " · ") }
        return captions.first { TextColumns.count($0) <= width } ?? name
    }

    private static func lag(of engine: String, _ entry: JSONValue, profile: String?) -> String? {
        let state = entry["state"].stringValue ?? upState
        guard state != downState else { return "\(engine): down" }
        if let rung = entry["rung"].stringValue, let top = topRungs[engine] {
            let stockByChoice = engine == "services" && rung == ProfileSpec.stockName && profile == ProfileSpec.stockName
            if !top.contains(rung) && !stockByChoice { return "\(engine): \(rung)" }
        }
        return state == upState ? nil : "\(engine): \(state)"
    }
}

enum ByteText {
    private static let units = ["KiB", "MiB", "GiB", "TiB"]

    static func short(_ bytes: Int64) -> String {
        var value = Double(max(0, bytes)) / 1024
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        let digits = value >= 100 || unit == 0 ? 0 : 1
        return String(format: "%.\(digits)f %@", value, units[unit])
    }
}
