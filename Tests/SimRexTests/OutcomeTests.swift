import SimRexCore
import Testing
@testable import SimRexMCP

@Suite struct OutcomeTests {
    private struct Reply: ToolDispatching {
        let value: JSONValue

        func call(_ name: String, arguments: JSONValue, reason: String?) async throws -> JSONValue { value }
    }

    @Test func incompleteCleanupRetainsPathsForRecovery() async throws {
        let result: JSONValue = ["policy": "delete", "leftovers": ["unremoved.log"]]
        let invoker = ToolInvoker(dispatcher: Reply(value: result), tools: ToolCatalog.all)
        let response = await invoker.result(name: "sim_down", arguments: ["sim": "test"])
        let text = try #require(response["content"].arrayValue?.first?["text"].stringValue)
        let body = try JSONValue.parse(text)
        #expect(response["isError"] == true)
        #expect(body["error"]["code"] == "cleanup_incomplete")
        #expect(body["leftovers"] == ["unremoved.log"])
    }

    @Test func quietDoesNotProveLaunchAndAnimationDoesNotDisproveIt() {
        let exited: JSONValue = ["readiness": "exited", "settled": "quiet"]
        let animating: JSONValue = ["readiness": "ready", "settled": "timeout"]
        for tool in ["app_launch", "app_build_run"] {
            #expect(ToolOutcome.failure(tool, in: exited)?.code == "app_exited")
            #expect(ToolOutcome.failure(tool, in: animating) == nil)
        }
    }
}
