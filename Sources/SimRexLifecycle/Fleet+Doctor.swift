import Foundation
import SimRexCore

extension Fleet {
    public func doctor() async -> JSONValue {
        let deadline = Deadline.after(.seconds(30))
        var problems: [String] = []
        let manager = FileManager.default

        if !manager.isExecutableFile(atPath: toolchain.simctl) {
            problems.append("simctl is missing from \(toolchain.developerDir); install Xcode and run xcode-select -s")
        }
        if toolchain.idbCompanion == nil {
            problems.append("idb_companion not found, so the ui_* tools will not work; run: brew tap meta/fb && brew trust meta/fb && brew install meta/fb/idb")
        }
        if toolchain.rex == nil {
            problems.append("rex not found, so the simulator pane cannot open; install Rex or set REX_BIN_DIR")
        }

        var runtimes: [JSONValue] = []
        var defaultDevice: JSONValue = ["name": .string(DeviceCatalog.defaultDeviceName), "present": false]
        do {
            let catalog = try await catalog(deadline: deadline)
            runtimes = catalog.runtimes.map { runtime in
                let cache = runtime.runtimeRoot.map { $0 + "/System/Library/Caches/com.apple.dyld/dyld_sim_shared_cache_arm64" }
                let hasCache = cache.map(manager.fileExists(atPath:)) ?? false
                if runtime.isAvailable, !hasCache {
                    problems.append("\(runtime.identifier) has no prebuilt dyld cache, so its first boot will be slow; reinstall the runtime in Xcode Settings > Components")
                }
                return ["identifier": .string(runtime.identifier), "name": .string(runtime.name), "version": .string(runtime.version),
                        "build": JSONValue(runtime.buildversion), "available": .bool(runtime.isAvailable), "dyld_cache": .bool(hasCache),
                        "device_types": JSONValue(runtime.supportedDeviceTypes.count)]
            }
            if catalog.runtimes.filter(\.isAvailable).isEmpty {
                problems.append("no simulator runtime is installed; add one in Xcode Settings > Components")
            }
            if let type = try? catalog.deviceType(named: DeviceCatalog.defaultDeviceName) {
                let runtime = catalog.newestRuntime(supporting: type.identifier)
                defaultDevice = ["name": .string(type.name), "identifier": .string(type.identifier), "present": true, "runtime": JSONValue(runtime?.identifier)]
                if runtime == nil { problems.append("no installed runtime supports \(type.name); pass device and os to sim_up, or install a newer runtime") }
            } else {
                problems.append("the default device \(DeviceCatalog.defaultDeviceName) is not installed; pass device to sim_up")
            }
        } catch {
            problems.append("simctl could not list runtimes: \(ToolFailure(error).message)")
        }

        let records = (try? ledger.all()) ?? []
        let spares: [JSONValue] = records.filter { $0.phase == .spare }.map {
            ["sim": .string($0.udid), "device": .string($0.deviceName), "os": .string($0.osVersion), "profile": JSONValue($0.profile.name),
             "state": $0.holder == nil ? "ready" : "warming"]
        }
        var volume = home.root
        while !manager.fileExists(atPath: volume.path), volume.pathComponents.count > 1 { volume = volume.deletingLastPathComponent() }
        if access(volume.path, W_OK | X_OK) != 0 {
            problems.append("the SimRex home \(home.root.path) cannot be written to; set SIMREX_HOME to a folder you can write to")
        }
        let space = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let free = space?.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil } ?? space?.volumeAvailableCapacity.map(Int64.init)
        if let free, free < 5_000_000_000 {
            problems.append("less than 5 GB is free on the volume holding \(home.root.path); delete simulators with sim_down or run gc")
        }

        return [
            "ok": .bool(problems.isEmpty),
            "xcode": ["developer_dir": .string(toolchain.developerDir), "simctl": .string(toolchain.simctl)],
            "runtimes": .array(runtimes),
            "default_device": defaultDevice,
            "tools": ["idb_companion": JSONValue(toolchain.idbCompanion), "idb": JSONValue(toolchain.idb), "rex": JSONValue(toolchain.rex)],
            "home": ["path": .string(home.root.path), "device_set": .string(home.deviceSet.path), "free_bytes": free.map { JSONValue($0) } ?? .null],
            "sims": JSONValue(records.filter { $0.phase != .spare }.count),
            "spares": .array(spares),
            "spare_limit": JSONValue(spareLimit),
            "problems": JSONValue(problems),
        ]
    }
}
