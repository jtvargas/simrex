import Foundation
import SimRexCore
import SimRexMCP
import Synchronization
import Testing

private struct FakeDispatcher: ToolDispatching {
    let handler: @Sendable (String, JSONValue, String?) async throws -> JSONValue

    func call(_ name: String, arguments: JSONValue, reason: String?) async throws -> JSONValue {
        try await handler(name, arguments, reason)
    }
}

private func exchange(_ lines: [String], _ handler: @escaping @Sendable (String, JSONValue, String?) async throws -> JSONValue = { _, _, _ in ["ok": true] }) async throws -> [JSONValue] {
    let input = Pipe()
    let output = Pipe()
    let server = MCPServer(dispatcher: FakeDispatcher(handler: handler), input: input.fileHandleForReading, output: output.fileHandleForWriting)
    let reader = output.fileHandleForReading
    let collected = Task.detached { reader.readDataToEndOfFile() }
    input.fileHandleForWriting.write(Data((lines.joined(separator: "\n") + "\n").utf8))
    try input.fileHandleForWriting.close()
    await server.run()
    try output.fileHandleForWriting.close()
    return try await collected.value.split(separator: 0x0A).map { try JSONValue.parse(Data($0)) }
}

private func reply(_ replies: [JSONValue], id: JSONValue) -> JSONValue {
    replies.first { $0["id"] == id } ?? .null
}

private func body(_ result: JSONValue) -> JSONValue {
    let text = (result["content"].arrayValue ?? []).last { $0["type"] == "text" }?["text"].stringValue
    return text.flatMap { try? JSONValue.parse($0) } ?? .null
}

private let modernMeta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}"#

@Suite struct MCPTests {
    @Test func legacyHandshakeThenListAndCall() async throws {
        let replies = try await exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"ui_tap","arguments":{"sim":"A","label":"Sign in","reason":"open login"}}}"#,
        ]) { name, arguments, reason in
            ["tool": .string(name), "label": arguments["label"], "reason": JSONValue(reason)]
        }
        #expect(replies.count == 3)
        let initialized = reply(replies, id: 1)["result"]
        #expect(initialized["protocolVersion"] == "2025-06-18")
        #expect(initialized["capabilities"] == ["tools": ["listChanged": false]])
        #expect(initialized["serverInfo"]["name"] == "simrex")

        let tools = reply(replies, id: 2)["result"]["tools"].arrayValue ?? []
        #expect(tools.map { $0["name"].stringValue } == ToolCatalog.all.map(\.name))
        let down = tools.first { $0["name"] == "sim_down" } ?? .null
        #expect(down["annotations"]["destructiveHint"] == true)
        #expect(down["annotations"]["readOnlyHint"] == false)
        #expect(down["inputSchema"]["type"] == "object")

        let called = reply(replies, id: 3)["result"]
        let expected: JSONValue = ["tool": "ui_tap", "label": "Sign in", "reason": "open login"]
        #expect(called == ["resultType": "complete", "content": [["type": "text", "text": .string(expected.serialized)]], "isError": false])
    }

    @Test func modernDiscoverAndCallWithVersionMeta() async throws {
        let replies = try await exchange([
            #"{"jsonrpc":"2.0","id":"d","method":"server/discover","params":{\#(modernMeta)}}"#,
            #"{"jsonrpc":"2.0","id":"c","method":"tools/call","params":{"name":"sim_list","arguments":{},\#(modernMeta)}}"#,
        ]) { _, _, reason in ["sims": [], "reason": JSONValue(reason)] }
        let discovered = reply(replies, id: "d")["result"]
        #expect(discovered["resultType"] == "complete")
        #expect(discovered["supportedVersions"] == ["2026-07-28", "2025-11-25"])
        #expect(discovered["_meta"]["io.modelcontextprotocol/serverInfo"]["name"] == "simrex")
        let called = reply(replies, id: "c")["result"]
        #expect(called["resultType"] == "complete")
        #expect(body(called) == ["sims": [], "reason": nil])
    }

    @Test func unsupportedModernVersionIsRejected() async throws {
        let replies = try await exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2031-01-01"}}}"#,
        ])
        let error = reply(replies, id: 1)["error"]
        #expect(error["code"] == -32022)
        #expect(error["data"]["supported"] == ["2026-07-28", "2025-11-25"])
        #expect(error["data"]["requested"] == "2031-01-01")
    }

    @Test func failingToolBecomesErrorResultWithHint() async throws {
        let replies = try await exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ui_tap","arguments":{"sim":"A","id":"missing"}}}"#,
        ]) { _, _, _ in throw ToolFailure("element_not_found", "no element with id 'missing'", hint: "call ui_describe", retryable: true) }
        let message = reply(replies, id: 1)
        #expect(message["error"].isNull)
        let expected: JSONValue = ["error": ["code": "element_not_found", "message": "no element with id 'missing'", "hint": "call ui_describe", "retryable": true]]
        #expect(message["result"]["isError"] == true)
        #expect(message["result"]["content"] == [["type": "text", "text": .string(expected.serialized)]])
    }

    @Test func imageResultBecomesImageBlock() async throws {
        let replies = try await exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ui_screenshot","arguments":{"sim":"A"}}}"#,
        ]) { _, _, _ in ["image": ["data": "aGVsbG8=", "mime": "image/jpeg"], "width": 402, "height": 874, "scale": 3] }
        let result = reply(replies, id: 1)["result"]
        let rest: JSONValue = ["width": 402, "height": 874, "scale": 3]
        #expect(result["content"] == [
            ["type": "image", "data": "aGVsbG8=", "mimeType": "image/jpeg"],
            ["type": "text", "text": .string(rest.serialized)],
        ])
    }

    @Test func cancelledCallIsSilentWhileConcurrentCallCompletes() async throws {
        let replies = try await exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ui_wait","arguments":{"sim":"A"}}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"logs_query","arguments":{"sim":"A"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#,
        ]) { name, _, _ in
            if name == "ui_wait" { try? await Task.sleep(for: .seconds(20)) }
            return ["tool": .string(name)]
        }
        #expect(replies.map { $0["id"] } == [2])
        #expect(replies.first.map { body($0["result"]) } == ["tool": "logs_query"])
    }

    @Test(arguments: [true, false])
    func cancellationReachesWorkWithStalledOrLostOutput(readerLost: Bool) async throws {
        let input = Pipe()
        let output = Pipe()
        let (events, feed) = AsyncStream.makeStream(of: String.self)
        let server = MCPServer(dispatcher: FakeDispatcher { _, _, _ in
            feed.yield("running")
            do {
                try await Task.sleep(for: .seconds(30))
                return .emptyObject
            } catch is CancellationError {
                feed.yield("cancelled")
                throw CancellationError()
            }
        }, input: input.fileHandleForReading, output: output.fileHandleForWriting, instructions: String(repeating: "x", count: 1 << 20))
        let task = Task {
            await server.run()
            feed.yield("stopped")
        }
        defer {
            task.cancel()
            feed.finish()
        }
        func nextEvent() async throws -> String? {
            try await within(.seconds(2)) {
                var iterator = events.makeAsyncIterator()
                return await iterator.next()
            }
        }
        try input.fileHandleForWriting.write(contentsOf: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ui_wait","arguments":{"sim":"A"}}}"#.utf8) + Data([10]))
        let started = try await nextEvent()
        #expect(started == "running")
        if readerLost {
            try output.fileHandleForReading.close()
        } else {
            let requests = [
                #"{"jsonrpc":"2.0","id":2,"method":"initialize"}"#,
                #"{"jsonrpc":"2.0","id":3,"method":"ping"}"#,
                #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#,
            ]
            try input.fileHandleForWriting.write(contentsOf: Data((requests.joined(separator: "\n") + "\n").utf8))
        }
        let first = try await nextEvent()
        if !readerLost {
            #expect(first == "cancelled")
            let results = Task.detached { output.fileHandleForReading.readDataToEndOfFile() }
            try input.fileHandleForWriting.close()
            await task.value
            try output.fileHandleForWriting.close()
            let replies = try await results.value.split(separator: 10).map { try JSONValue.parse(Data($0)) }
            #expect(replies.map { $0["id"] } == [2, 3])
        }
        let second = try await nextEvent()
        #expect([first, second].compactMap { $0 }.sorted() == ["cancelled", "stopped"])
    }

    @Test func revisionThatRequiresBatchesIsNegotiatedDown() async throws {
        let replies = try await exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{}}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2030-01-01","capabilities":{}}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"initialize","params":{"protocolVersion":"2020-01-01","capabilities":{}}}"#,
        ])
        #expect(reply(replies, id: 1)["result"]["protocolVersion"] == "2024-11-05")
        #expect(reply(replies, id: 2)["result"]["protocolVersion"] == "2025-11-25")
        #expect(reply(replies, id: 3)["result"]["protocolVersion"] == "2025-11-25")
    }

    @Test func reportedPhaseTravelsInProgressNotificationBeforeTheResult() async throws {
        let replies = try await exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"sim_up","arguments":{},"_meta":{"progressToken":"p"}}}"#,
        ]) { _, _, _ in
            ProgressScope.report?("booting")
            return ["sim": "A"]
        }
        #expect(replies.count == 2)
        #expect(replies.first?["method"] == "notifications/progress")
        #expect(replies.first?["params"]["progressToken"] == "p")
        #expect(replies.first?["params"]["message"].stringValue?.hasPrefix("booting") == true)
        #expect(replies.last?["id"] == 1)
    }

    @Test func cancelledFleetCallRunsToCompletionWithoutAReply() async throws {
        let finished = Mutex(false)
        let replies = try await exchange([
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"sim_up","arguments":{}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#,
        ]) { _, _, _ in
            try await Task.sleep(for: .milliseconds(200))
            finished.withLock { $0 = true }
            return ["sim": "A"]
        }
        #expect(replies.isEmpty)
        #expect(finished.withLock { $0 })
    }

    @Test func integerAndStringIdsAreEchoedUnchanged() async throws {
        let replies = try await exchange([
            #"{"jsonrpc":"2.0","id":7,"method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":"7","method":"ping"}"#,
            #"{"jsonrpc":"2.0","id":"req-a","method":"nope"}"#,
        ])
        #expect(replies.map { $0["id"] } == [7, "7", "req-a"])
        #expect(replies[0]["result"] == .emptyObject)
        #expect(replies[2]["error"]["code"] == -32601)
    }
}
