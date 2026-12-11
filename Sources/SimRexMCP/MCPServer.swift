import Foundation
import SimRexCore

public struct MCPServer: Sendable {
    public static let defaultInstructions = """
        SimRex runs slim iOS simulators that you drive with these tools.
        1. For an isolated simulator, call sim_up without a name. Pass the returned `sim` UDID to the other tools and keep `acquired` and `generation` for cleanup. sim_list shows existing simulators.
        2. Read the screen with ui_describe before acting, and again after anything that changes it. Use ui_screenshot only when the accessibility tree is not enough.
        3. Tap by `id` or `label` with ui_tap (coordinates are the last resort); use ui_wait instead of sleeping.
        4. Apple background services are off to save memory. Call services_require before testing push, purchases, universal links, iCloud and the like.
        5. Read logs with logs_query: start from the log_cursor that sim_up returns and pass each next_cursor to the following call.
        6. Only if `acquired` was true, finish with sim_down using that `sim` UDID and `generation`. Do not stop a simulator you resumed.
        Give a short `reason` on tools that accept it, so the person watching the simulator sees why you act. Errors carry a `hint` naming the next call to make.
        """

    private static let retainedLineBytes = 65_536
    private static let outputWatchInterval = Duration.milliseconds(250)

    private let input: FileHandle
    private let writer: LineWriter
    private let invoker: ToolInvoker
    private let calls: InFlightCalls
    private let toolList: JSONValue
    private let instructions: String

    public init(dispatcher: any ToolDispatching, tools: [ToolSpec] = ToolCatalog.all, input: FileHandle = .standardInput,
                output: FileHandle = .standardOutput, instructions: String = MCPServer.defaultInstructions) {
        self.input = input
        let calls = InFlightCalls()
        self.calls = calls
        self.writer = LineWriter(output) { calls.close() }
        self.invoker = ToolInvoker(dispatcher: dispatcher, tools: tools)
        self.toolList = ToolListing.result(for: tools)
        self.instructions = instructions
    }

    public func run() async {
        guard let flags = writer.start() else { return }
        await withTaskCancellationHandler {
            let watch = Task { [calls, writer] in
                while !Task.isCancelled {
                    if writer.readerIsGone {
                        writer.close()
                        calls.close()
                        return
                    }
                    try? await Task.sleep(for: Self.outputWatchInterval)
                }
            }
            await withCheckedContinuation { done in
                DispatchQueue(label: "simrex.mcp.input").async {
                    consumeInput()
                    done.resume()
                }
            }
            await calls.drain()
            await writer.finish(restoring: flags)
            watch.cancel()
            await watch.value
        } onCancel: {
            writer.close()
            calls.close()
        }
    }

    public func stop() async {
        writer.close()
        calls.close()
        await calls.drain()
    }

    private func consumeInput() {
        let descriptor = input.fileDescriptor
        var waiting = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        var line = Data()
        var overflowed = false
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: Self.retainedLineBytes) { buffer in
            guard let base = buffer.baseAddress else { return }
            while !calls.isClosed {
                let ready = poll(&waiting, 1, 100)
                if ready == 0 { continue }
                let count = ready < 0 ? -1 : read(descriptor, base, buffer.count)
                if count < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    Diagnostics.report("input failed: \(String(cString: strerror(errno)))")
                    calls.close()
                    return
                }
                if count == 0 {
                    if overflowed { writer.send(Reply.failure(.null, .oversizedLine)) } else { receive(line) }
                    return
                }
                var offset = 0
                while offset < count && !calls.isClosed {
                    let newline = memchr(base + offset, 0x0A, count - offset)
                    let end = newline.map { UnsafeRawPointer(base).distance(to: UnsafeRawPointer($0)) } ?? count
                    let length = end - offset
                    if length > MCPProtocol.maximumLineBytes - line.count { overflowed = true }
                    if !overflowed { line.append(base + offset, count: length) }
                    if newline != nil {
                        if overflowed { writer.send(Reply.failure(.null, .oversizedLine)) } else { receive(line) }
                        line.removeAll(keepingCapacity: line.count <= Self.retainedLineBytes)
                        overflowed = false
                    }
                    offset = end + 1
                }
            }
        }
    }

    private func receive(_ line: Data) {
        guard line.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) else { return }
        switch Incoming(line: line) {
        case .ignored:
            return
        case .invalid(let id, let error):
            writer.send(Reply.failure(id, error))
        case .notification(let method, let params):
            guard method == "notifications/cancelled" else { return }
            switch params["requestId"] {
            case .string, .number: calls.cancel(params["requestId"].serialized)
            default: Diagnostics.report("notifications/cancelled without a requestId")
            }
        case .request(let id, let method, let params):
            answer(id: id, method: method, params: params, bytes: line.count)
        }
    }

    private func answer(id: JSONValue, method: String, params: JSONValue, bytes: Int) {
        if let error = MCPProtocol.versionError(in: params) {
            writer.send(Reply.failure(id, error))
            return
        }
        switch method {
        case "initialize":
            writer.send(Reply.success(id, MCPProtocol.initializeResult(params: params, instructions: instructions)))
        case "ping":
            writer.send(Reply.success(id, .emptyObject))
        case "server/discover":
            writer.send(Reply.success(id, MCPProtocol.discoverResult(instructions: instructions)))
        case "tools/list":
            writer.send(Reply.success(id, toolList))
        case "tools/call":
            if let error = startCall(id: id, params: params, bytes: bytes) { writer.send(Reply.failure(id, error)) }
        default:
            writer.send(Reply.failure(id, .unknownMethod(method)))
        }
    }

    private func startCall(id: JSONValue, params: JSONValue, bytes: Int) -> RPCError? {
        guard let name = params["name"].stringValue else { return .invalidParams("name must be a string naming a tool from tools/list") }
        let arguments = params["arguments"].isNull ? JSONValue.emptyObject : params["arguments"]
        guard arguments.objectValue != nil else { return .invalidParams("arguments must be an object") }
        let progress = ProgressBeat(token: params["_meta"]["progressToken"], tool: name, writer: writer)
        let key = id.serialized
        let started = calls.begin(key, bytes: bytes, interruptible: invoker.isInterruptible(name)) { [invoker, calls, writer] token in
            let result = await progress.during(while: { calls.awaitsAnswer(key, token: token) }) { await invoker.result(name: name, arguments: arguments) }
            guard calls.claimAnswer(key, token: token) else { return }
            writer.send(Reply.success(id, result))
        }
        switch started {
        case .started: return nil
        case .busy:
            let failure = ToolFailure("busy", "the MCP server has reached its pending call or byte limit",
                                      hint: "wait for earlier calls to finish or cancel them, then retry with fewer parallel calls or smaller arguments", retryable: true)
            writer.send(Reply.success(id, invoker.failed(failure)))
            return nil
        case .duplicate: return .invalidRequest("a tools/call with this id is still running")
        case .closed: return .invalidRequest("the server is shutting down")
        }
    }
}
