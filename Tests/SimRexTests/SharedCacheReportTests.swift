import Foundation
import Testing
import SimRexCore
@testable import SimRexServices

@Suite struct SharedCacheReportTests {
    private let ios27 = "com.apple.CoreSimulator.SimRuntime.iOS-27-1"
    private let mac272 = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 4)
    private let high = SharedCacheSample(dirtyBytes: 89 * 1_048_576)

    @Test func unavailableIsExplicitlyUnknown() {
        var result: JSONValue = ["profile": "stock"]
        ServiceReport.addCacheDiagnostics(to: &result, sample: nil, runtime: ios27, macOS: mac272)
        #expect(result == ["profile": "stock", "shared_cache_unshared": .null])
    }

    @Test func thresholdReportsMeasurementWithoutWarning() {
        var result = JSONValue.emptyObject
        let sample = SharedCacheSample(dirtyBytes: 16 * 1_048_576)
        ServiceReport.addCacheDiagnostics(to: &result, sample: sample, runtime: ios27, macOS: mac272)
        #expect(result == [
            "shared_cache_unshared": false, "shared_cache_dirty_bytes": 16_777_216,
            "shared_cache_detail": "sharingd: 16 MiB dirty __DATA_CONST.",
        ])
    }

    @Test func smallMeasurementsRetainMeaningfulUnits() {
        for (bytes, size) in [(512, "512 B"), (884 * 1024, "884 KiB")] {
            var result = JSONValue.emptyObject
            let sample = SharedCacheSample(dirtyBytes: Int64(bytes))
            ServiceReport.addCacheDiagnostics(to: &result, sample: sample, runtime: ios27, macOS: mac272)
            #expect(result["shared_cache_detail"] == .string("sharingd: \(size) dirty __DATA_CONST."))
        }
    }

    @Test func roundingPreservesWhichSideOfThresholdWasMeasured() throws {
        for offset in [Int64(-1), 1] {
            var result = JSONValue.emptyObject
            let sample = SharedCacheSample(dirtyBytes: 16 * 1_048_576 + offset)
            ServiceReport.addCacheDiagnostics(to: &result, sample: sample, runtime: ios27, macOS: mac272)
            let detail = try #require(result["shared_cache_detail"].stringValue)
            #expect(detail.contains(offset > 0 ? ">16 MiB" : "<16 MiB"))
            if offset > 0 {
                let note = try #require(result["cost_note"].stringValue)
                #expect(note.contains("sharingd: >16 MiB dirty"))
            }
        }
    }

    @Test func suspectedSharingReportsEvidenceAndTargetedUpdate() throws {
        for patch in [0, 4] {
            var result = JSONValue.emptyObject
            let host = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: patch)
            ServiceReport.addCacheDiagnostics(to: &result, sample: high, runtime: ios27, macOS: host)
            #expect(result["shared_cache_unshared"] == true)
            #expect(result["shared_cache_dirty_bytes"] == JSONValue(high.dirtyBytes))
            let detail = try #require(result["shared_cache_detail"].stringValue)
            #expect(detail.contains("sharingd"))
            #expect(detail.contains("89 MiB"))
            #expect(detail.contains("dirty __DATA_CONST"))
            let hint = try #require(result["shared_cache_hint"].stringValue)
            #expect(hint.contains("macOS 27.3 or later"))
            let note = try #require(result["cost_note"].stringValue)
            #expect(note.contains("sharingd: 89 MiB dirty"))
            #expect(note.contains(hint))
        }
    }

    @Test func otherHostsAndRuntimesGetNeutralGuidance() throws {
        let cases: [(OperatingSystemVersion, String)] = [
            (.init(majorVersion: 27, minorVersion: 1, patchVersion: 0), ios27),
            (.init(majorVersion: 27, minorVersion: 3, patchVersion: 0), ios27),
            (.init(majorVersion: 28, minorVersion: 2, patchVersion: 0), ios27),
            (mac272, "iOS-26-2"), (mac272, "iOS-28-0"), (mac272, "tvOS-27-1"), (mac272, "iOS"),
        ]
        for (host, runtime) in cases {
            var result = JSONValue.emptyObject
            ServiceReport.addCacheDiagnostics(to: &result, sample: high, runtime: runtime, macOS: host)
            let hint = try #require(result["shared_cache_hint"].stringValue)
            #expect(hint.contains("another runtime"))
            let note = try #require(result["cost_note"].stringValue)
            #expect(note.contains(hint))
            #expect(!note.contains("27.3"))
        }
    }
}
