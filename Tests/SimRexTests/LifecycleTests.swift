import Foundation
import Testing
@testable import SimRexCore
@testable import SimRexLifecycle

@Suite struct LifecycleTests {
    private static func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("simrex-lifecycle-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func record(_ udid: String, name: String) -> SimRecord {
        SimRecord(udid: udid, name: name, deviceType: "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro",
                  runtime: "com.apple.CoreSimulator.SimRuntime.iOS-27-2", setPath: "/set", phase: .leased, policy: .keep,
                  profile: ProfileSpec(name: "slim", except: ["push"]), idleSeconds: 600, createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                  lastUsedAt: Date(timeIntervalSince1970: 1_800_000_060), holder: "agent", project: "/work", paths: ["/private/var/tmp/a"])
    }

    @Test func ledgerKeepsEveryRecordUnderConcurrentWriters() async throws {
        let folder = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = Ledger(home: Home(root: folder))
        let shared = Self.record("SHARED", name: "shared")
        #expect(try ledger.insert(shared) == nil)
        #expect(ledger.record("SHARED") == shared)

        let writers = ["A", "B"].map { writer in
            Task.detached {
                for index in 0..<40 {
                    _ = try ledger.insert(Self.record("\(writer)-\(index)", name: "\(writer)\(index)"))
                    try ledger.update("SHARED") { $0.paths.append("/\(writer)/\(index)") }
                }
            }
        }
        for writer in writers { try await writer.value }

        let all = try ledger.all()
        #expect(all.count == 81)
        #expect(Set(all.map(\.udid)).count == 81)
        let paths = try #require(ledger.record("SHARED")).paths
        #expect(paths.count == 81)
        #expect(Set(paths).count == 81)
        let rival = try ledger.insert(Self.record("LATE", name: "shared")) { $0.name == "shared" }
        #expect(rival?.udid == "SHARED")
        #expect(ledger.record("LATE") == nil)
    }

    @Test func renewalInvalidatesCleanupAndDeletionExcludesResume() throws {
        let folder = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = Ledger(home: Home(root: folder))
        let sim = Self.record(UUID().uuidString, name: "shared")
        _ = try ledger.insert(sim)
        let acquire = try Acquisition(UpRequest(name: sim.udid.lowercased(), project: "/elsewhere"))
        let legacy = try #require(try acquire.existing(in: ledger.all()))
        let first = try ledger.finishTransition(acquire.renew(legacy, in: ledger, profile: nil))
        #expect(first.project == sim.project)
        #expect(first.generation != nil)
        let starting = try acquire.renew(first, in: ledger, profile: nil)
        #expect(try ledger.claimRetirement(starting, policy: .delete) == nil)
        let second = try ledger.finishTransition(starting)
        #expect(second.generation != first.generation)
        #expect(try ledger.claimRetirement(first, policy: .delete) == nil)
        #expect(try ledger.claimRetirement(first, policy: .keep) == nil)
        let deleting = try #require(try ledger.claimRetirement(second, policy: .delete))
        #expect(throws: ToolFailure.self) { try acquire.renew(second, in: ledger, profile: nil) }
        #expect(try ledger.claimRetirement(deleting, policy: .delete) == nil)
        #expect(ledger.record(sim.udid)?.phase == .deleting)
    }

    @Test func projectAliasesCannotLeaseTwoSparesOrChangeAnExplicitTarget() throws {
        let folder = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = Ledger(home: Home(root: folder))
        let project = folder.appendingPathComponent("project")
        let alias = folder.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: project)
        var spare = Self.record(UUID().uuidString, name: "spare")
        spare.phase = .spare
        spare.holder = nil
        _ = try ledger.insert(spare)
        spare.udid = UUID().uuidString
        _ = try ledger.insert(spare)
        let target = DeviceTarget(deviceType: spare.deviceType, runtime: spare.runtime)
        let first = try Acquisition(UpRequest(project: alias.path))
        let other = try Acquisition(UpRequest(project: project.path))
        let lease = try #require(try first.leaseSpare(in: ledger, name: "demo", target: target, profile: spare.profile))
        #expect(lease.generation != nil)
        #expect(try other.leaseSpare(in: ledger, name: "other", target: target, profile: spare.profile) == nil)
        #expect(try other.existing(in: ledger.all())?.udid == lease.udid)
        let wrongDevice = try Acquisition(UpRequest(name: "demo", device: "iPhone 17"))
        let wrongOS = try Acquisition(UpRequest(name: lease.udid, os: "26.4"))
        #expect(throws: ToolFailure.self) { try wrongDevice.existing(in: ledger.all()) }
        #expect(throws: ToolFailure.self) { try wrongOS.existing(in: ledger.all()) }
    }

    @Test func spareCapacityCountsConcurrentWarmersAndEvictsOnlyUnclaimedLRU() async throws {
        let folder = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = Ledger(home: Home(root: folder))
        let writers = (0..<4).map { index in
            Task.detached {
                var spare = Self.record("S\(index)", name: "spare")
                spare.phase = .spare
                spare.runtime = "runtime-\(index)"
                spare.holder = ProcessClaim.warming.mark()
                return try ledger.admitSpare(spare, limit: 3)
            }
        }
        for writer in writers { _ = try await writer.value }
        let spares = try ledger.all()
        try #require(spares.count == 3)
        guard case .done = try ledger.planSpare(like: nil, limit: 0) else {
            Issue.record("evicted a live warmer")
            return
        }
        try ledger.update(spares[1].udid) { $0.holder = nil; $0.lastUsedAt.addTimeInterval(20) }
        try ledger.update(spares[2].udid) { $0.holder = nil; $0.lastUsedAt.addTimeInterval(10) }
        guard case .evict(let victim) = try ledger.planSpare(like: Self.record("NEW", name: "new"), limit: 3) else {
            Issue.record("a new configuration did not displace the least recently used spare")
            return
        }
        #expect(victim.udid == spares[2].udid)
        #expect(ledger.record(victim.udid)?.phase == .deleting)
        guard case .evict(let last) = try ledger.planSpare(like: nil, limit: 0) else {
            Issue.record("disabling spares did not release the remaining ready device")
            return
        }
        #expect(last.udid == spares[1].udid)
    }

    @Test func ledgerNamesDamagedRecordsAndSalvagesTheirPaths() throws {
        let folder = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = Home(root: folder)
        let ledger = Ledger(home: home)
        #expect(try ledger.insert(Self.record("GOOD", name: "good")) == nil)
        #expect(try ledger.insert(Self.record("CUT", name: "cut")) == nil)
        let whole = try Data(contentsOf: home.record("GOOD"))
        try whole.prefix(120).write(to: home.record("CUT"))
        try Data(#"{"udid": "DRIFT", "paths": ["/private/var/tmp/com.apple.launchd.Cs3jFaZNZZ"]}"#.utf8).write(to: home.record("DRIFT"))

        let (records, damaged) = try ledger.snapshot()
        #expect(records.map(\.udid) == ["GOOD"])
        #expect(damaged == ["CUT", "DRIFT"])
        #expect(ledger.salvagedPaths("DRIFT") == ["/private/var/tmp/com.apple.launchd.Cs3jFaZNZZ"])
        #expect(ledger.salvagedPaths("CUT").isEmpty)
    }

    @Test func resolutionPicksTheRuntimeThatSupportsTheDevice() throws {
        let fixture = """
        [
          {"isAvailable": true, "version": "27.2", "buildversion": "24B91016s", "platform": "iOS", "name": "iOS 27.2",
           "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4",
           "supportedDeviceTypes": [{"name": "iPhone Duo", "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"}]},
          {"isAvailable": true, "version": "27.2", "buildversion": "24B8117", "platform": "iOS", "name": "iOS 27.2",
           "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
           "supportedDeviceTypes": [{"name": "iPhone 18 Pro", "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"},
                                    {"name": "iPhone 17", "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17"}]},
          {"isAvailable": true, "version": "26.4", "buildversion": "23E100", "platform": "iOS", "name": "iOS 26.4",
           "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-26-4",
           "supportedDeviceTypes": [{"name": "iPhone 17", "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17"}]}
        ]
        """
        let runtimes = try JSONDecoder().decode([SimRuntime].self, from: Data(fixture.utf8))
        let catalog = DeviceCatalog(runtimes: runtimes, deviceTypes: runtimes.flatMap(\.supportedDeviceTypes))
        let pro = "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"
        let main = "com.apple.CoreSimulator.SimRuntime.iOS-27-2"

        #expect(try catalog.resolve(device: nil, os: nil) == DeviceTarget(deviceType: pro, runtime: main))
        #expect(try catalog.resolve(device: "iphone 18 pro", os: "iOS 27.2") == DeviceTarget(deviceType: pro, runtime: main))
        #expect(try catalog.resolve(device: "iPhone Duo", os: "iOS 27.2").runtime == "com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4")
        #expect(try catalog.resolve(device: "iPhone Duo", os: nil).runtime == "com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4")
        #expect(try catalog.resolve(device: "iPhone 17", os: nil).runtime == main)
        #expect(try catalog.resolve(device: "iPhone 17", os: "26.4").runtime == "com.apple.CoreSimulator.SimRuntime.iOS-26-4")
        #expect(throws: ToolFailure.self) { try catalog.resolve(device: "iPhone 18 Pro", os: "iOS 26.4") }
        #expect(throws: ToolFailure.self) { try catalog.resolve(device: "iPhone 3G", os: nil) }
    }

    @Test func auditReportsWhatStillExistsAndPassesWhenNothingDoes() async throws {
        let folder = try Self.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = FileManager.default
        let home = Home(root: folder.appendingPathComponent("home"))
        let root = home.root.deletingLastPathComponent()
        let layout = HostLayout(varTmp: root.appendingPathComponent("var-tmp"), tmp: root.appendingPathComponent("tmp"),
                                userTemp: root.appendingPathComponent("user-temp"), library: root.appendingPathComponent("Library"))
        let quiet = SilentRunner()
        let audit = Audit(home: home, layout: layout, runner: quiet, probe: ProcessProbe { [] })
        let udid = "99DBFF41-0622-4A73-9004-E9F58F3DE4A9"
        let store = layout.varTmp.appendingPathComponent("com.apple.CoreSimulator.SimDevice.\(udid)")
        let socket = layout.varTmp.appendingPathComponent("com.apple.launchd.Cs3jFaZNZZ")
        let nested = layout.library.appendingPathComponent("Caches/some.tool/\(udid).cache")
        let report = layout.diagnosticReports.appendingPathComponent("backboardd-2026-12-10.ips")
        for directory in [store, socket, nested.deletingLastPathComponent(), layout.diagnosticReports, layout.tmp, layout.userTemp] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data().write(to: nested)
        try Data("{\"platform\":7}\n\"coalitionName\" : \"com.apple.CoreSimulator.SimDevice.\(udid)\",\n".utf8).write(to: report)
        try Data("{\"platform\":7}\n\"coalitionName\" : \"com.apple.CoreSimulator.SimDevice.OTHER\",\n".utf8)
            .write(to: layout.diagnosticReports.appendingPathComponent("other-2026-12-10.ips"))

        let deadline = Deadline.after(.seconds(10))
        let found = await audit.leftovers(udid: udid, recorded: [socket.path], warmers: [], deadline: deadline)
        #expect(Set(found) == [store.path, socket.path, nested.path, report.path])

        for leftover in [store, socket, nested, report] { try manager.removeItem(at: leftover) }
        #expect(await audit.leftovers(udid: udid, recorded: [socket.path], warmers: [], deadline: deadline).isEmpty)

        let listing = "4523 launchd_sim /set/\(udid)/data/var/run/launchd_bootstrap.plist\n4600 /usr/local/bin/simrex host \(udid)\n"
            + "4700 /usr/bin/pgrep -fl (launchd_sim|idb_companion|SimulatorFrameworkBridge|simrex host).*\(udid)\n"
        let orphan = SimProcess(pid: 4800, udid: udid, executable: "/RuntimeRoot/usr/libexec/UserEventAgent", dataPath: "/set/\(udid)/data")
        let stranger = SimProcess(pid: 4900, udid: "OTHER", executable: "/RuntimeRoot/usr/libexec/UserEventAgent", dataPath: "/set/OTHER/data")
        let alive = Audit(home: home, layout: layout, runner: SilentRunner(listing: listing), probe: ProcessProbe { [orphan, stranger] })
        #expect(await alive.leftovers(udid: udid, recorded: [], warmers: [], deadline: deadline).count == 3)
        #expect(await alive.leftovers(udid: udid, recorded: [], warmers: [4600], deadline: deadline)
            == ["process 4523 launchd_sim /set/\(udid)/data/var/run/launchd_bootstrap.plist", "process 4800 UserEventAgent (simulator daemon)"])
    }

    @Test func processArgumentsYieldTheSimulatorOnlyFromTheEnvironment() {
        func block(arguments: [String], environment: [String]) -> ArraySlice<UInt8> {
            var bytes = withUnsafeBytes(of: Int32(arguments.count)) { Array($0) }
            bytes += Array("/RuntimeRoot/usr/libexec/backboardd".utf8) + [0, 0, 0]
            for text in arguments + environment { bytes += Array(text.utf8) + [0] }
            return (bytes + [0, 0])[...]
        }
        let daemon = block(arguments: ["backboardd", "-x"], environment: ["PATH=/usr/bin", "SIMULATOR_SHARED_RESOURCES_DIRECTORY=/set/U1/data", "SIMULATOR_UDID=U1"])
        #expect(ProcessArguments.simulatorProcess(pid: 7, arguments: daemon)
            == SimProcess(pid: 7, udid: "U1", executable: "/RuntimeRoot/usr/libexec/backboardd", dataPath: "/set/U1/data"))
        let lookalike = block(arguments: ["grep", "SIMULATOR_UDID=U1"], environment: ["PATH=/usr/bin"])
        #expect(ProcessArguments.simulatorProcess(pid: 8, arguments: lookalike) == nil)
    }
}

private struct SilentRunner: CommandRunning {
    var listing = ""

    func run(_ command: Command, deadline: Deadline) async throws -> CommandOutput {
        CommandOutput(status: listing.isEmpty ? 1 : 0, stdout: Data(listing.utf8), stderr: Data())
    }
}
