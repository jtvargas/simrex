enum HostWire {
    static let handshakeRequest = 0
    static let eventBacklog = 1 << 20
    static let replyBacklog = 64 << 20
}
