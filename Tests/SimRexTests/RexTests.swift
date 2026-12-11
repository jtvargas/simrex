import CoreGraphics
import Foundation
import Testing
@testable import SimRexCore
@testable import SimRexRex

@Suite struct RexTests {
    private func view(zoomed: String? = nil, active: String = "window:1", floating: [Double]? = nil) -> JSONValue {
        var window: JSONValue = [
            "window_id": "window:1", "label": "App",
            "layers": [[
                "kind": "tiled", "bounds": [0, 0, 1, 1],
                "layout": ["rect": [0, 0, 1, 1], "split": [
                    "before": ["rect": [0, 0, 0.65, 1], "block_id": "block:agent"],
                    "after": ["rect": [0.65, 0, 0.35, 1], "split": [
                        "before": ["rect": [0.65, 0, 0.35, 0.7], "block_id": "block:sim"],
                        "after": ["rect": [0.65, 0.7, 0.35, 0.3], "block_id": "block:logs"],
                    ]],
                ]],
            ]],
        ]
        if let zoomed { window["zoomed_block_id"] = .string(zoomed) }
        if let floating {
            let layer: JSONValue = ["kind": "floating", "bounds": .array(floating.map(JSONValue.number)), "layout": ["rect": [0, 0, 1, 1], "block_id": "block:popup"]]
            window["layers"] = .array((window["layers"].arrayValue ?? []) + [layer])
        }
        let other: JSONValue = ["window_id": "window:2", "label": "Notes", "layers": []]
        return ["revision": 7, "label": "projects", "active_window_id": .string(active), "windows": [window, other]]
    }

    @Test func nestedSplitRectIsFoundAndShown() {
        let placement = RexLayout.placement(of: "block:sim", in: view())
        #expect(placement?.rect == CGRect(x: 0.65, y: 0, width: 0.35, height: 0.7))
        #expect(placement?.shown == true)
        #expect(placement?.sessionLabel == "projects")
        #expect(placement?.windowTitle == "App - projects")
        #expect(placement?.otherWindowTitles == ["Notes - projects"])
    }

    @Test func hiddenBehindAnotherTabZoomOrFloatingLayer() {
        let inactive = RexLayout.placement(of: "block:sim", in: view(active: "window:2"))
        #expect(inactive?.shown == false)
        #expect(inactive?.inLayout == true)
        #expect(RexLayout.placement(of: "block:sim", in: view(zoomed: "block:agent"))?.shown == false)
        #expect(RexLayout.placement(of: "block:sim", in: view(floating: [0.5, 0.1, 0.4, 0.4]))?.shown == false)
        #expect(RexLayout.placement(of: "block:sim", in: view(floating: [0.0, 0.8, 0.3, 0.2]))?.shown == true)
    }

    @Test func zoomedPaneFillsTheWindow() {
        let placement = RexLayout.placement(of: "block:sim", in: view(zoomed: "block:sim"))
        #expect(placement?.rect == CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(placement?.shown == true)
    }

    @Test func resumeRecordMatchesRexTestVector() {
        let resume = RexResume(token: "dummy-token-replace-me")
        let report = resume.report(arguments: ["/Users/me/.local/bin/simrex", "attach", "demo-18pro"], pid: 4242, time: 1_796_947_200)
        #expect(report == "\u{1B}]7577;pid=4242:time=1796947200:argv=L1VzZXJzL21lLy5sb2NhbC9iaW4vc2ltcmV4,YXR0YWNo,ZGVtby0xOHBybw==:mac=0bcf90893aa2d1234e5ca8b4f296a2e361b24bcb8054fee61c79eeee93a3126e\u{1B}\\")
        #expect(resume.clear(pid: 4242, time: 1_796_947_260).hasSuffix("clear=1:mac=ed2d6a5c451b2894fffe28506e769534aff6c59261308d3aef8cab2935bbb79b\u{1B}\\"))
    }

    @Test func aLongStatusMessageIsCutBetweenCharacters() throws {
        let report = RexStatus.report(.error, message: String(repeating: "a", count: 1999) + "é👩‍👩‍👧 tail")
        let encoded = try #require(report.split(separator: "msg=").last?.dropLast(2))
        let bytes = try #require(Data(base64Encoded: String(encoded)))
        #expect(String(validatingUTF8: bytes.map { CChar(bitPattern: $0) } + [0]) == String(repeating: "a", count: 1999))
    }

    @Test func aPaneEntryWhoseProcessIdWasReusedIsNotAlive() {
        var entry = PaneEntry(block: "block:1", pid: getpid(), udid: "U", name: "n")
        #expect(entry.isAlive)
        entry.started = (entry.started ?? 0) - 60
        #expect(!entry.isAlive)
    }
}
