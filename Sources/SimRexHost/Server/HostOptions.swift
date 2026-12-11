struct HostOptions: Sendable {
    var engineStart = Duration.seconds(60)
    var engineStop = Duration.seconds(5)
    var engineStatus = Duration.seconds(10)
    var cancelGrace = Duration.seconds(5)
    var bootPoll = Duration.seconds(2)
    var bootMisses = 2
    var paneWindow = Duration.seconds(120)
    var retirement = Duration.seconds(120)
    var claimPatience = Duration.seconds(10)
    var ledgerTouch = Duration.seconds(15)
    var defaultTimeout = Duration.seconds(30)
    var requestsPerClient = 32
    var requestsTotal = 128
    var watchesSignals = true

    static let standard = HostOptions()
}
