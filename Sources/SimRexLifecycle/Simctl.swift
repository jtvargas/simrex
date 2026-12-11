import Foundation
import SimRexCore

struct SimDevice: Sendable, Equatable {
    let udid: String
    let name: String
    let state: String
    let deviceType: String
    let runtime: String
    let dataBytes: Int64

    var isBooted: Bool { state == "Booted" }
    var isShutdown: Bool { state == "Shutdown" }
}

struct SimDeviceType: Decodable, Sendable, Equatable {
    let name: String
    let identifier: String
}

struct SimRuntime: Decodable, Sendable, Equatable {
    let identifier: String
    let name: String
    let version: String
    let buildversion: String?
    let isAvailable: Bool
    let platform: String?
    let runtimeRoot: String?
    let supportedDeviceTypes: [SimDeviceType]

    private enum CodingKeys: String, CodingKey {
        case identifier, name, version, buildversion, isAvailable, platform, runtimeRoot, supportedDeviceTypes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        identifier = try container.decode(String.self, forKey: .identifier)
        name = try container.decode(String.self, forKey: .name)
        version = try container.decode(String.self, forKey: .version)
        buildversion = try container.decodeIfPresent(String.self, forKey: .buildversion)
        isAvailable = try container.decodeIfPresent(Bool.self, forKey: .isAvailable) ?? true
        platform = try container.decodeIfPresent(String.self, forKey: .platform)
        runtimeRoot = try container.decodeIfPresent(String.self, forKey: .runtimeRoot)
        supportedDeviceTypes = try container.decodeIfPresent([SimDeviceType].self, forKey: .supportedDeviceTypes) ?? []
    }

    func supports(_ deviceType: String) -> Bool {
        supportedDeviceTypes.contains { $0.identifier == deviceType }
    }

    var versionNumbers: [Int] {
        version.split(separator: ".").map { Int($0) ?? 0 }
    }
}

struct BootStage: Sendable, Equatable {
    let elapsed: String
    let summary: String
}

struct Simctl: Sendable {
    let toolchain: Toolchain
    let runner: any CommandRunning
    let setPath: String?

    func devices(deadline: Deadline) async throws -> [SimDevice] {
        let listing = try await decode(DeviceListing.self, ["list", "devices", "--json"], deadline: deadline)
        return listing.devices.flatMap { runtime, entries in
            entries.map {
                SimDevice(udid: $0.udid, name: $0.name, state: $0.state, deviceType: $0.deviceTypeIdentifier ?? "", runtime: runtime,
                          dataBytes: $0.dataPathSize ?? 0)
            }
        }
    }

    func device(_ udid: String, deadline: Deadline) async throws -> SimDevice? {
        try await devices(deadline: deadline).first { $0.udid == udid }
    }

    func runtimes(deadline: Deadline) async throws -> [SimRuntime] {
        try await decode(RuntimeListing.self, ["list", "runtimes", "--json"], deadline: deadline).runtimes
    }

    func deviceTypes(deadline: Deadline) async throws -> [SimDeviceType] {
        try await decode(DeviceTypeListing.self, ["list", "devicetypes", "--json"], deadline: deadline).devicetypes
    }

    func create(name: String, deviceType: String, runtime: String, deadline: Deadline) async throws -> String {
        let udid = try await checked(["create", name, deviceType, runtime], deadline: deadline).trimmed
        guard UUID(uuidString: udid) != nil else {
            throw SimRexError.commandFailed(command: "simctl create", status: 0, detail: "unexpected output: \(udid.prefix(200))")
        }
        return udid
    }

    func rename(_ udid: String, to name: String, deadline: Deadline) async throws {
        try await checked(["rename", udid, name], deadline: deadline)
    }

    func boot(_ udid: String, deadline: Deadline) async throws {
        try await tolerating(["current state: Booted"], ["boot", udid], deadline: deadline)
    }

    func bootstatus(_ udid: String, deadline: Deadline, progress: @Sendable (BootStage) -> Void) async throws {
        let output = try await checked(["bootstatus", udid, "-b"], deadline: deadline)
        BootStatusParser.stages(in: output.text).forEach(progress)
    }

    @discardableResult
    func shutdown(_ udid: String, deadline: Deadline) async throws -> Bool {
        try await !tolerating(["current state: Shutdown", "Invalid device"], ["shutdown", udid], deadline: deadline)
    }

    @discardableResult
    func delete(_ udid: String, deadline: Deadline) async throws -> Bool {
        try await !tolerating(["Invalid device"], ["delete", udid], deadline: deadline)
    }

    func launchdPid(_ udid: String, deadline: Deadline) async throws -> Int32? {
        let pattern = "launchd_sim .*/\(udid)/data/var/run/launchd_bootstrap.plist"
        let output = try await runner.run(Command("/usr/bin/pgrep", ["-f", pattern]), deadline: deadline)
        return output.text.split(whereSeparator: \.isNewline).compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }.first
    }

    private func command(_ arguments: [String]) throws -> Command {
        if let setPath {
            try FileManager.default.createDirectory(atPath: setPath, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        return toolchain.simctlCommand(set: setPath, arguments)
    }

    @discardableResult
    private func checked(_ arguments: [String], deadline: Deadline) async throws -> CommandOutput {
        try await runner.checked(command(arguments), deadline: deadline)
    }

    @discardableResult
    private func tolerating(_ phrases: [String], _ arguments: [String], deadline: Deadline) async throws -> Bool {
        let command = try command(arguments)
        let output = try await runner.run(command, deadline: deadline)
        if output.succeeded { return false }
        if phrases.contains(where: { output.errorText.contains($0) || output.text.contains($0) }) { return true }
        throw SimRexError.commandFailed(command: command.description, status: output.status, detail: output.errorText.isEmpty ? output.trimmed : output.errorText)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ arguments: [String], deadline: Deadline) async throws -> T {
        let output = try await checked(arguments, deadline: deadline)
        do {
            return try JSONDecoder().decode(type, from: output.stdout)
        } catch {
            throw SimRexError.commandFailed(command: "simctl " + arguments.joined(separator: " "), status: 0, detail: "unreadable JSON: \(error.localizedDescription)")
        }
    }

    private struct DeviceListing: Decodable {
        let devices: [String: [Entry]]

        struct Entry: Decodable {
            let udid: String
            let name: String
            let state: String
            let deviceTypeIdentifier: String?
            let dataPathSize: Int64?
        }
    }

    private struct RuntimeListing: Decodable {
        let runtimes: [SimRuntime]
    }

    private struct DeviceTypeListing: Decodable {
        let devicetypes: [SimDeviceType]
    }
}

enum BootStatusParser {
    static func stages(in text: String) -> [BootStage] {
        var stages: [BootStage] = []
        var pendingElapsed: String?
        for line in text.split(whereSeparator: \.isNewline) {
            if let marker = line.range(of: "Elapsed=") {
                pendingElapsed = String(line[marker.upperBound...].prefix { $0.isNumber || $0 == ":" })
                continue
            }
            let summary = line.trimmingCharacters(in: .whitespaces)
            guard let elapsed = pendingElapsed, !summary.isEmpty else { continue }
            pendingElapsed = nil
            if stages.last?.summary != summary { stages.append(BootStage(elapsed: elapsed, summary: summary)) }
        }
        return stages
    }
}
