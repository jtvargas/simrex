import Foundation
import Testing
import SimRexCore
@testable import SimRexAutomation

@Suite struct AutomationTests {
    @Test func lostAcknowledgementDoesNotReplayInput() async throws {
        var sends = 0
        do {
            try await BackendLadder.Operation.mutation.execute {
                sends += 1
                if sends == 1 { throw BackendFault.transport("connection reset") }
            } recover: { _ in Issue.record("a mutation entered recovery") }
            Issue.record("delivery was not confirmed")
        } catch let failure as ToolFailure {
            #expect(failure.code == "outcome_unknown")
            #expect(!failure.retryable)
            #expect(failure.hint?.contains("ui_describe") == true)
        }
        #expect(sends == 1)
    }

    @Test func safeReadResumesAfterConnectionRepair() async throws {
        var repaired = false
        let value = try await BackendLadder.Operation.read.execute {
            guard repaired else { throw BackendFault.transport("connection reset") }
            return "new screen"
        } recover: { _ in repaired = true }
        #expect(value == "new screen")
    }

    @Test func interruptedDisplayInputCannotFallThroughToHID() async throws {
        let human = ToolFailure("human_control", "interrupted by pane")
        await #expect(throws: human) { try await UIDriver.throughDisplay { throw human } }
        do {
            _ = try await UIDriver.throughDisplay { throw ToolFailure("input_refused", "key up refused") }
            Issue.record("partial input must not be replayed")
        } catch let failure as ToolFailure {
            #expect(failure.code == "outcome_unknown")
            #expect(!failure.retryable)
        }
        let sent = try await UIDriver.throughDisplay { throw ToolFailure("display_unavailable", "not running") }
        #expect(!sent)
    }

    @Test func textFocusRequiresActiveEditableControlEvenBeyondListingLimit() throws {
        let document = try AccessibilityDocument.parse(Data(#"""
        {"elements":[{"type":"Application","children":[
          {"type":"Button","focused":true},
          {"type":"TextField","focused":false,"traits":["Selected","TextEntry"]},
          {"type":"TextView","focused":true,"traits":["ReadOnly"]},
          {"type":"SecureTextField","focused":true,"enabled":false}
        ]}]}
        """#.utf8))
        #expect(document.snapshot(limit: 1)["text_focused"].boolValue == false)
        #expect(document.snapshot(limit: 1, filtered: true)["text_focused"].isNull)

        for field in [#"{"type":"SecureTextField","focused":true}"#, #"{"type":"Other","traits":["SearchField","IsEditing"],"focused":false}"#] {
            let tree = #"{"elements":[{"type":"Application","children":[{"type":"Button"},{"type":"Other","children":[\#(field)]}]}]}"#
            let snapshot = try AccessibilityDocument.parse(Data(tree.utf8)).snapshot(limit: 1)
            #expect(snapshot["text_focused"].boolValue == true)
        }
    }
}
