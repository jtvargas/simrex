import Foundation
import Testing
@testable import SimRexCore

@Suite struct WireTests {
    @Test func framesSurviveArbitraryChunking() throws {
        let frames: [WireFrame] = [
            .hello(ClientHello(name: "pane", kind: .pane, subscribe: ["input"], pid: 7)),
            .request(WireRequest(id: 1, method: "ui_tap", params: ["sim": "A", "x": 12.5, "label": "Sign in\nnow"], reason: "open login", timeoutMs: 3000)),
            .response(WireResponse(id: 1, error: ToolFailure("element_not_found", "no element", hint: "call ui_describe", retryable: true), revision: 9)),
            .event(HostEvent(EventName.input, ["phase": "down", "x": 0.5, "y": 0.25], origin: 3)),
        ]
        let stream = try frames.reduce(Data()) { try $0 + $1.line() }
        for chunkSize in [1, 7, 64, stream.count] {
            var framer = LineFramer()
            var decoded: [WireFrame] = []
            var offset = 0
            while offset < stream.count {
                let end = min(stream.count, offset + chunkSize)
                decoded += try framer.append(stream.subdata(in: offset..<end)).map(WireFrame.parse)
                offset = end
            }
            #expect(decoded == frames)
        }
    }

    @Test func integersStayIntegersOnTheWire() throws {
        let value: JSONValue = ["pid": 5458, "ratio": 0.38, "big": 4_000_000_000]
        #expect(value.serialized == #"{"big":4000000000,"pid":5458,"ratio":0.38}"#)
        #expect(try JSONValue.parse(value.serialized) == value)
    }
}
