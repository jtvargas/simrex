import Foundation
import SimRexCore

struct ClientRegistry {
    struct Session {
        let channel: FrameChannel
        var info: ClientInfo?
    }

    private var sessions: [Int: Session] = [:]
    private var lastClient = ClientInfo.host.id

    private static let unreadable = ResponseLine.encode(.failure(HostFailure.unreadableFrame), request: HostWire.handshakeRequest, revision: 0)

    mutating func admit(_ descriptor: Int32, post: @escaping HostSignal.Post) {
        lastClient += 1
        let client = lastClient
        let channel = FrameChannel(descriptor: descriptor, refusal: Self.unreadable, onFrame: { post(.frame(client, $0)) }, onClose: { _ in post(.closed(client)) })
        sessions[client] = Session(channel: channel)
        channel.activate()
    }

    mutating func identify(_ client: Int, as hello: ClientHello) -> ClientInfo? {
        guard sessions[client] != nil, sessions[client]?.info == nil else { return nil }
        let info = ClientInfo(id: client, name: hello.name, kind: hello.kind)
        sessions[client]?.info = info
        return info
    }

    mutating func remove(_ client: Int) -> Session? {
        sessions.removeValue(forKey: client)
    }

    func info(_ client: Int) -> ClientInfo? {
        sessions[client]?.info
    }

    func channel(_ client: Int) -> FrameChannel? {
        sessions[client]?.channel
    }

    func closeAll(reason: String) {
        for session in sessions.values { session.channel.close(reason: reason) }
    }
}
