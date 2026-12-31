import Foundation
import SimRexCore
import Testing
@testable import SimRexServices
@testable import simrex

@Suite struct SharedCacheDoctorTests {
    private func services(_ bytes: Int64?) -> JSONValue {
        var report = JSONValue.emptyObject
        ServiceReport.addCacheDiagnostics(to: &report, sample: bytes.map { SharedCacheSample(dirtyBytes: $0) },
                                          runtime: "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
                                          macOS: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1))
        return report
    }

    @Test func settledWarningOffersActionWithoutFailingDoctor() throws {
        let report = services(89 * 1_048_576)
        let checks = DoctorChecks.sharedCache(.success(["services": report]))
        let check = try #require(checks.first)
        #expect(check.level == .warn)
        #expect(check.detail.contains("sharingd"))
        #expect(check.detail.contains("89 MiB"))
        #expect(check.fix?.contains("macOS 27.3") == true)
        let result: JSONValue = ["checks": .array(checks.map(\.json))]
        #expect(!DoctorFormat.failed(result))
        #expect(DoctorFormat.text(result).contains("1 check needs attention"))
        let features: JSONValue = ["features": [["id": "storekit", "ok": false, "disabled": ["com.apple.storekitd"]]]]
        let text = ServicesFormat.doctor(report.merging(features), sim: "demo")
        #expect(text.contains("com.apple.storekitd"))
        #expect(text.contains("89 MiB"))
        #expect(text.contains("macOS 27.3"))
    }

    @Test func noReadingIsNotMistakenForAHealthyCacheOrAnUpdateWarning() throws {
        let checks = DoctorChecks.sharedCache(.success(["services": services(nil)]))
        let pending = try #require(checks.first)
        #expect(pending.level == .info)
        #expect(pending.fix == nil)
        #expect(!DoctorFormat.text(["checks": [pending.json]]).contains("needs attention"))
        let healthy = try #require(DoctorChecks.sharedCache(.success(["services": services(884 * 1024)])).first)
        #expect(healthy.level == .ok)
        #expect(healthy.fix == nil)
        #expect(healthy.detail.contains("sharingd"))
    }
}
