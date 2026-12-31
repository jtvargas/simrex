// From the repo root, with two booted simulators idle in the same app:
// swiftc -O Sources/SimRexServices/Engine/SimProcessTree.swift scripts/measure-simulators.swift -o /tmp/measure
// /tmp/measure SIMREX_UDID STOCK_UDID
//
// Three paired one-second intervals. Each tree includes launchd_sim and its descendants,
// not the host UI or shared CoreSimulator services. Processes, threads and summed physical
// footprint are end snapshots. CPU (user + system), wakeups, context switches and disk I/O
// are interval deltas for matching PID + start time only. Short-lived work can be missed.
// previousOnly/currentOnly count unmatched readable processes; unreadable counts missing
// end readings (included in processes, excluded from threads and footprint).

import Darwin
import Foundation

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

private let microsecondsPerTick: Double = {
    var scale = mach_timebase_info_data_t()
    mach_timebase_info(&scale)
    return Double(scale.numer) / Double(scale.denom) / 1_000
}()

private struct Reading {
    let usage: rusage_info_v2
    let threads: Int32
    let switches: Int32

    init?(_ pid: pid_t, asOf tick: UInt64) {
        var task = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size else { return nil }
        var info = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard status == 0, info.ri_proc_start_abstime <= tick else { return nil }
        usage = info
        threads = task.pti_threadnum
        switches = task.pti_csw
    }
}

private struct Snapshot {
    let root: pid_t
    let processes: Int
    let tick: UInt64
    var readings: [pid_t: Reading] = [:]

    init(_ udid: String) {
        guard let tree = SimProcessTree.capture(udid: udid), let launchd = tree.oldest(named: "launchd_sim") else {
            fail("Both simulators must be booted and visible to this user.")
        }
        root = launchd.pid
        processes = tree.members.count
        readings.reserveCapacity(processes)
        let start = mach_absolute_time()
        for member in tree.members {
            readings[member.pid] = Reading(member.pid, asOf: start)
        }
        tick = start + (mach_absolute_time() - start) / 2
        guard readings[root] != nil else { fail("Cannot read simulator root counters.") }
    }
}

private struct Interval: Encodable {
    let elapsedUS: Int
    let processes, unreadable, previousOnly, currentOnly: Int
    var threads = 0
    var footprintBytes: UInt64 = 0
    let cpuUS: Int
    var interruptWakeups: UInt64 = 0
    var packageIdleWakeups: UInt64 = 0
    var contextSwitches: UInt64 = 0
    var diskReadBytes: UInt64 = 0
    var diskWrittenBytes: UInt64 = 0

    init(_ before: Snapshot, _ after: Snapshot) {
        guard before.root == after.root,
              before.readings[before.root]?.usage.ri_proc_start_abstime == after.readings[after.root]?.usage.ri_proc_start_abstime
        else { fail("A simulator restarted during sampling.") }
        elapsedUS = Int((Double(after.tick - before.tick) * microsecondsPerTick).rounded())
        processes = after.processes
        unreadable = processes - after.readings.count
        var matched = 0
        var cpuTicks: UInt64 = 0
        for (pid, current) in after.readings {
            let end = current.usage
            threads += Int(current.threads)
            footprintBytes += end.ri_phys_footprint
            guard let previous = before.readings[pid], previous.usage.ri_proc_start_abstime == end.ri_proc_start_abstime else { continue }
            let start = previous.usage
            matched += 1
            cpuTicks += end.ri_user_time + end.ri_system_time - start.ri_user_time - start.ri_system_time
            interruptWakeups += end.ri_interrupt_wkups - start.ri_interrupt_wkups
            packageIdleWakeups += end.ri_pkg_idle_wkups - start.ri_pkg_idle_wkups
            contextSwitches += UInt64(UInt32(bitPattern: current.switches &- previous.switches))
            diskReadBytes += end.ri_diskio_bytesread - start.ri_diskio_bytesread
            diskWrittenBytes += end.ri_diskio_byteswritten - start.ri_diskio_byteswritten
        }
        previousOnly = before.readings.count - matched
        currentOnly = after.readings.count - matched
        cpuUS = Int((Double(cpuTicks) * microsecondsPerTick).rounded())
    }
}

@main
private enum Measure {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 3, let simrex = UUID(uuidString: args[1]), let stock = UUID(uuidString: args[2]), simrex != stock else {
            fail("Usage: measure SIMREX_UDID STOCK_UDID (two distinct UUIDs)")
        }
        func capture() async -> (simrex: Snapshot, stock: Snapshot) {
            async let a = Snapshot(simrex.uuidString)
            async let b = Snapshot(stock.uuidString)
            return await (a, b)
        }
        let start = ContinuousClock.now
        var before = await capture()
        var results: [[String: Interval]] = []
        for second in 1...3 {
            try await Task.sleep(until: start + .seconds(second), tolerance: .milliseconds(1), clock: .continuous)
            let after = await capture()
            results.append(["simrex": Interval(before.simrex, after.simrex), "stock": Interval(before.stock, after.stock)])
            before = after
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        print(String(decoding: try encoder.encode(results), as: UTF8.self))
    }
}
