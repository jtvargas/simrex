import Foundation
import SimRexCore

public final class HostConnection: Sendable {
    private static let bufferedEvents = 4096
    private static let transportGrace = Duration.seconds(5)
    private static let defaultTimeout = Duration.seconds(30)

    public let welcome: HostWelcome
    public let events: AsyncStream<HostEvent>
    private let channel: FrameChannel
    private let link: ClientLink

    private init(welcome: HostWelcome, events: AsyncStream<HostEvent>, channel: FrameChannel, link: ClientLink) {
        self.welcome = welcome
        self.events = events
        self.channel = channel
        self.link = link
    }

    deinit {
        channel.close()
    }

    public var revision: Int { link.revision }

    var isOpen: Bool { link.isOpen }

    public static func connect(socket: URL, hello: ClientHello, deadline: Deadline) async throws -> HostConnection {
        let descriptor = try UnixSocket.connect(to: socket)
        let (events, feed) = AsyncStream.makeStream(of: HostEvent.self, bufferingPolicy: .bufferingNewest(bufferedEvents))
        let link = ClientLink(socket: socket, feed: feed)
        let channel = FrameChannel(descriptor: descriptor, onFrame: { frame, _ in
            link.receive(frame)
            return nil
        }, onClose: { link.shut(reason: $0) })
        channel.activate()
        do {
            let line = try WireFrame.hello(hello).line()
            let reply = try await link.exchange(ClientLink.welcomeIdentifier, operation: "hello", within: deadline.remaining) {
                channel.send(line, backlogLimit: HostWire.replyBacklog)
            }
            guard case .welcome(let welcome) = reply else { throw HostFailure.unexpectedReply("hello") }
            return HostConnection(welcome: welcome, events: events, channel: channel, link: link)
        } catch {
            channel.close()
            throw (error as? Undelivered)?.failure ?? error
        }
    }

    public func request(_ method: String, params: JSONValue, reason: String?, timeout: Duration?) async throws -> JSONValue {
        do {
            return try await deliver(method, params: params, reason: reason, timeout: timeout)
        } catch let undelivered as Undelivered {
            throw undelivered.failure
        }
    }

    func deliver(_ method: String, params: JSONValue, reason: String?, timeout: Duration?) async throws -> JSONValue {
        let identifier = link.nextIdentifier()
        let request = WireRequest(id: identifier, method: method, params: params, reason: reason, timeoutMs: timeout?.milliseconds)
        guard let line = try? WireFrame.request(request).line() else { throw HostFailure.unencodable("the arguments of \(method)") }
        guard line.count <= LineFramer.maximumLineBytes else { throw HostFailure.oversizedArguments(method, bytes: line.count) }
        let limit = (timeout ?? ToolCatalog.spec(method)?.timeout ?? Self.defaultTimeout) + Self.transportGrace
        let reply: ClientLink.Reply
        do {
            reply = try await link.exchange(identifier, operation: method, within: limit) { [channel] in
                channel.send(line, backlogLimit: HostWire.replyBacklog)
            }
        } catch is CancellationError {
            withdraw(identifier)
            throw CancellationError()
        }
        guard case .result(let result) = reply else { throw HostFailure.unexpectedReply(method) }
        return result
    }

    public func close() {
        channel.close()
    }

    private func withdraw(_ identifier: Int) {
        let cancel = WireRequest(id: link.nextIdentifier(), method: HostMethod.cancel, params: ["request": JSONValue(identifier)])
        guard let line = try? WireFrame.request(cancel).line() else { return }
        channel.send(line, backlogLimit: HostWire.replyBacklog)
    }
}
