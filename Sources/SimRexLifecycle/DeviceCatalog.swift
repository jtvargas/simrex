import Foundation
import SimRexCore

struct DeviceTarget: Sendable, Equatable {
    let deviceType: String
    let runtime: String
}

struct DeviceCatalog: Sendable {
    static let defaultDeviceName = "iPhone 18 Pro"

    let runtimes: [SimRuntime]
    let deviceTypes: [SimDeviceType]

    func resolve(device: String?, os: String?) throws -> DeviceTarget {
        let deviceType = try deviceType(named: device ?? Self.defaultDeviceName)
        let runtime = try runtime(named: os, supporting: deviceType)
        return DeviceTarget(deviceType: deviceType.identifier, runtime: runtime.identifier)
    }

    func deviceType(named name: String) throws -> SimDeviceType {
        let wanted = Self.normalized(name)
        let known = deviceTypes + runtimes.flatMap(\.supportedDeviceTypes)
        let match = known.first { Self.normalized($0.name) == wanted }
            ?? known.first { $0.identifier.lowercased() == name.lowercased() }
            ?? known.first { Self.normalized(Self.shortIdentifier($0.identifier)) == wanted }
        guard let match else {
            throw ToolFailure("unknown_device", "no device model is called '\(name)'",
                              hint: "use one of: \(bootableDeviceNames().prefix(12).joined(separator: ", "))")
        }
        return match
    }

    func newestRuntime(supporting deviceType: String) -> SimRuntime? {
        Self.newest(runtimes.filter { $0.isAvailable && $0.supports(deviceType) })
    }

    private func runtime(named os: String?, supporting deviceType: SimDeviceType) throws -> SimRuntime {
        let supporting = runtimes.filter { $0.isAvailable && $0.supports(deviceType.identifier) }
        guard let os else {
            guard let newest = Self.newest(supporting) else {
                throw ToolFailure("no_runtime", "no installed runtime supports \(deviceType.name)",
                                  hint: "install a simulator runtime in Xcode Settings > Components, or pass one of these devices: \(bootableDeviceNames().prefix(12).joined(separator: ", "))")
            }
            return newest
        }
        let named = runtimes.filter { Self.matches($0, os) }
        guard !named.isEmpty else {
            throw ToolFailure("unknown_os", "no installed runtime is called '\(os)'",
                              hint: "installed: \(Self.unique(runtimes.filter(\.isAvailable).map(\.name)).joined(separator: ", "))")
        }
        guard let chosen = Self.newest(named.filter { $0.isAvailable && $0.supports(deviceType.identifier) }) else {
            let alternatives = Self.unique(supporting.map(\.name))
            let hint = alternatives.isEmpty
                ? "\(os) supports: \(Self.unique(named.flatMap(\.supportedDeviceTypes).map(\.name)).prefix(12).joined(separator: ", "))"
                : "\(deviceType.name) runs on: \(alternatives.joined(separator: ", "))"
            throw ToolFailure("unsupported_combination", "\(os) does not support \(deviceType.name)", hint: hint)
        }
        return chosen
    }

    private func bootableDeviceNames() -> [String] {
        let ordered = runtimes.filter(\.isAvailable).sorted { Self.isNewer($0, than: $1) }
        return Self.unique(ordered.flatMap(\.supportedDeviceTypes).map(\.name))
    }

    static func matches(_ record: SimRecord, device: String?, os: String?) -> Bool {
        if let device, device.caseInsensitiveCompare(record.deviceType) != .orderedSame,
           normalized(device) != normalized(shortIdentifier(record.deviceType)) { return false }
        guard let os else { return true }
        let wanted = normalized(os)
        return record.runtime.caseInsensitiveCompare(os) == .orderedSame || normalized(shortIdentifier(record.runtime)) == wanted
            || normalized(record.osVersion) == wanted || record.osVersion.split(separator: " ").last.map(String.init) == os
    }

    private static func matches(_ runtime: SimRuntime, _ os: String) -> Bool {
        let wanted = normalized(os)
        return normalized(runtime.name) == wanted || runtime.identifier.lowercased() == os.lowercased() || runtime.version == os
            || normalized(shortIdentifier(runtime.identifier)) == wanted
    }

    private static func newest(_ candidates: [SimRuntime]) -> SimRuntime? {
        candidates.max { isNewer($1, than: $0) }
    }

    private static func isNewer(_ left: SimRuntime, than right: SimRuntime) -> Bool {
        if left.versionNumbers != right.versionNumbers { return right.versionNumbers.lexicographicallyPrecedes(left.versionNumbers) }
        if left.identifier.count != right.identifier.count { return left.identifier.count < right.identifier.count }
        return left.identifier < right.identifier
    }

    private static func shortIdentifier(_ identifier: String) -> String {
        identifier.split(separator: ".").last.map(String.init) ?? identifier
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}
