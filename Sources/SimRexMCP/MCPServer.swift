import Foundation
import SimRexCore

public struct MCPServer: Sendable {
    public static let defaultInstructions = """
        SimRex runs slim iOS simulators that you drive with these tools.
        1. Start with sim_up; pass the `sim` handle it returns to every other tool. sim_list shows simulators that already exist.
        2. Read the screen with ui_describe before acting, and again after anything that changes it. Use ui_screenshot only when the accessibility tree is not enough.
        3. Tap by `id` or `label` with ui_tap (coordinates are the last resort); use ui_wait instead of sleeping.
        4. Apple background services are off to save memory. Call services_require before testing push, purchases, universal links, iCloud and the like.
        5. Read logs with logs_query: start from the log_cursor that sim_up returns and pass each next_cursor to the following call.
        6. Finish with sim_down; an ephemeral simulator is deleted with no leftovers.
        Give a short `reason` on tools that accept it, so the person watching the simulator sees why you act. Errors carry a `hint` naming the next call to make.
        """

    private static let retainedLineBytes = 65_536
    private static let outputWatchInterval = Duration.milliseconds(250)

    private let input: FileHandle
    private let writer: LineWriter
    private let invoker: ToolInvoker
    private let calls = InFlightCalls()
    private let toolList: JSONValue
    private let instructions: String

    public init(dispatcher: any ToolDispatching, tools: [ToolSpec] = ToolCatalog.all, input: FileHandle = .standardInput,
                output: FileHandle = .standardOutput, instructions: String = MCPServer.defaultInstructions) {
        self.input = input
        self.writer = LineWriter(output)
        self.invoker = ToolInvoker(dispatcher: dispatcher, tools: tools)
        self.toolList = ToolListing.result(for: tools)
        self.instructions = instructions
    }

    public func run() async {
        var line = Data()
        var overflowed = false
        do {
            for try await byte in input.bytes {
                guard byte == 0x0A else {
                    if line.count < MCPProtocol.maximumLineBytes { line.append(byte) } else { overflowed = true }
                    continue
                }
                if overflowed { await writer.send(Reply.failure(.null, .oversizedLine)) } else { await receive(line) }
                line.removeAll(keepingCapacity: line.count <= Self.retainedLineBytes)
                overflowed = false
            }
            if !overflowed { await receive(line) }
        } catch is CancellationError {
        } catch {
            Diagnostics.report("input failed: \(error.localizedDescription)")
        }
        if Task.isCancelled { calls.close() }
        let outputWatch = Task { [calls, writer] in
            while !Task.isCancelled {
                if writer.readerIsGone {
                    calls.close()
                    return
                }
                try? await Task.sleep(for: Self.outputWatchInterval)
            }
        }
        await calls.drain()
        outputWatch.cancel()
    }

    public func stop() async {
        calls.close()
        await calls.drain()
    }

    private func receive(_ line: Data) async {
        guard line.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) else { return }
        switch Incoming(line: line) {
        case .ignored:
            return
        case .invalid(let id, let error):
            await writer.send(Reply.failure(id, error))
        case .notification(let method, let params):
            guard method == "notifications/cancelled" else { return }
            switch params["requestId"] {
            case .string, .number: calls.cancel(params["requestId"].serialized)
            default: Diagnostics.report("notifications/cancelled without a requestId")
            }
        case .request(let id, let method, let params):
            await answer(id: id, method: method, params: params)
        }
    }

    private func answer(id: JSONValue, method: String, params: JSONValue) async {
        if let error = MCPProtocol.versionError(in: params) {
            await writer.send(Reply.failure(id, error))
            return
        }
        switch method {
        case "initialize":
            await writer.send(Reply.success(id, MCPProtocol.initializeResult(params: params, instructions: instructions)))
        case "ping":
            await writer.send(Reply.success(id, .emptyObject))
        case "server/discover":
            await writer.send(Reply.success(id, MCPProtocol.discoverResult(instructions: instructions)))
        case "tools/list":
            await writer.send(Reply.success(id, toolList))
        case "tools/call":
            if let error = startCall(id: id, params: params) { await writer.send(Reply.failure(id, error)) }
        default:
            await writer.send(Reply.failure(id, .unknownMethod(method)))
        }
    }

    private func startCall(id: JSONValue, params: JSONValue) -> RPCError? {
        guard let name = params["name"].stringValue else { return .invalidParams("name must be a string naming a tool from tools/list") }
        let arguments = params["arguments"].isNull ? JSONValue.emptyObject : params["arguments"]
        guard arguments.objectValue != nil else { return .invalidParams("arguments must be an object") }
        let progress = ProgressBeat(token: params["_meta"]["progressToken"], tool: name, writer: writer)
        let key = id.serialized
        let started = calls.begin(key, interruptible: invoker.isInterruptible(name)) { [invoker, calls, writer] in
            let result = await progress.during(while: { calls.awaitsAnswer(key) }) { await invoker.result(name: name, arguments: arguments) }
            guard calls.claimAnswer(key) else { return }
            await writer.send(Reply.success(id, result))
        }
        switch started {
        case .started: return nil
        case .duplicate: return .invalidRequest("a tools/call with this id is still running")
        case .closed: return .invalidRequest("the server is shutting down")
        }
    }
}
