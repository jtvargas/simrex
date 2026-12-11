import Foundation
import SimRexCore

extension Fleet {
    public func snapshot(_ handle: String, name: String, deadline: Deadline) async throws -> SnapshotResult {
        let record = try await resolve(handle)
        let label = try Self.snapshotLabel(name)
        let shutDown = try await quiesce(record, deadline: deadline)
        let folder = home.snapshotFolder(record.udid).appendingPathComponent(label)
        let manager = FileManager.default
        try manager.removeIfPresent(folder.path)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let skipped: [String]
        do {
            skipped = try await copy(home.deviceFolder(record.udid).appendingPathComponent("data"), to: folder.appendingPathComponent("data"), deadline: deadline)
        } catch {
            try? manager.removeIfPresent(folder.path)
            throw retryable(error, hint: "call snapshot again; nothing was changed in the simulator")
        }
        return SnapshotResult(udid: record.udid, name: label, path: folder.path, bytes: await sweeper.bytes(of: folder), shutDown: shutDown, skipped: skipped)
    }

    public func restore(_ handle: String, name: String, deadline: Deadline) async throws -> SnapshotResult {
        let record = try await resolve(handle)
        let label = try Self.snapshotLabel(name)
        let folder = home.snapshotFolder(record.udid).appendingPathComponent(label)
        let saved = folder.appendingPathComponent("data")
        guard PathProbe.exists(saved.path) else {
            let available = ((try? FileManager.default.contentsOfDirectory(atPath: home.snapshotFolder(record.udid).path)) ?? []).sorted()
            throw ToolFailure("snapshot_not_found", "'\(record.name)' has no snapshot named '\(label)'",
                              hint: available.isEmpty ? "take one first with snapshot" : "available: \(available.joined(separator: ", "))")
        }
        let shutDown = try await quiesce(record, deadline: deadline)
        let device = home.deviceFolder(record.udid)
        let live = device.appendingPathComponent("data")
        let incoming = device.appendingPathComponent("data.restoring")
        let outgoing = device.appendingPathComponent("data.replaced")
        let manager = FileManager.default
        try manager.removeIfPresent(incoming.path)
        try manager.removeIfPresent(outgoing.path)
        let skipped: [String]
        do {
            skipped = try await copy(saved, to: incoming, deadline: deadline)
            if PathProbe.exists(live.path) { try manager.moveItem(at: live, to: outgoing) }
            try manager.moveItem(at: incoming, to: live)
        } catch {
            try? manager.removeIfPresent(incoming.path)
            if !PathProbe.exists(live.path), PathProbe.exists(outgoing.path) { try? manager.moveItem(at: outgoing, to: live) }
            throw retryable(error, hint: "call restore again; the simulator's data was left as it was")
        }
        _ = await sweeper.remove([outgoing.path])
        return SnapshotResult(udid: record.udid, name: label, path: folder.path, bytes: await sweeper.bytes(of: folder), shutDown: shutDown, skipped: skipped)
    }

    private func quiesce(_ record: SimRecord, deadline: Deadline) async throws -> Bool {
        guard let device = try await simctl.device(record.udid, deadline: deadline) else {
            throw ToolFailure("sim_not_found", "'\(record.name)' is no longer in the device set", hint: "call gc to clear its record, then sim_up")
        }
        guard !device.isShutdown else { return false }
        await hosts.stop(udid: record.udid, deadline: deadline)
        await recordHeldSockets(record.udid, deadline: deadline)
        do {
            try await simctl.shutdown(record.udid, deadline: deadline)
        } catch {
            throw retryable(error, hint: "the simulator must be shut down first; call sim_down with policy keep, then try again")
        }
        return true
    }

    private func copy(_ source: URL, to destination: URL, deadline: Deadline) async throws -> [String] {
        let command = Command("/bin/cp", ["-cR", source.path, destination.path])
        let output = try await runner.run(command, deadline: deadline)
        if output.succeeded { return [] }
        let denied = ": Operation not permitted"
        let complaints = output.errorText.split(whereSeparator: \.isNewline).map(String.init)
        guard PathProbe.exists(destination.path), !complaints.isEmpty, complaints.allSatisfy({ $0.hasPrefix("cp: ") && $0.hasSuffix(denied) }) else {
            throw SimRexError.commandFailed(command: command.description, status: output.status, detail: String(output.errorText.prefix(400)))
        }
        return complaints.map { String($0.dropFirst(4).dropLast(denied.count)) }
    }

    private static func snapshotLabel(_ name: String) throws -> String {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, !label.hasPrefix("."), !label.contains("/"), label.count <= 100 else {
            throw ToolFailure("invalid", "'\(name)' cannot be used as a snapshot name", hint: "use a short name without slashes, for example \"logged-in\"")
        }
        return label
    }
}
