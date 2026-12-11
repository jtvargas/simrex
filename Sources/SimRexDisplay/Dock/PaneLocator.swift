import CoreGraphics
import Foundation
import SimRexCore

struct PaneLocator {
    struct Chrome: Equatable, Codable {
        var top: CGFloat
        var right: CGFloat

        static let measured = ["com.superlogical.rex": Chrome(top: 37, right: 16)]

        var isPlausible: Bool { top >= 0 && right >= 0 }

        func replacing(_ known: Chrome?, top: Bool, right: Bool) -> Chrome {
            guard let known else { return self }
            return Chrome(top: top ? self.top : known.top, right: right ? self.right : known.right)
        }
    }

    struct Layout: Equatable {
        var windowSize = CGSize.zero
        var paneSize = CGSize.zero
        var rect = CGRect(x: 0, y: 0, width: 1, height: 1)
    }

    private static let edgeMargin: CGFloat = 2
    private static let edgeShare: CGFloat = 0.001
    private static let restSeconds = 0.1
    private static let restDistance: CGFloat = 1
    private static let smallestCorrection: CGFloat = 0.5
    private static let largestCorrection: CGFloat = 8

    private(set) var origin: CGPoint?
    private(set) var isMeasured = false
    private(set) var chrome: Chrome?
    private(set) var layout = Layout()
    private var report: (local: CGPoint, pointer: CGPoint, time: Double)?

    init(chrome: Chrome? = nil) {
        self.chrome = chrome
    }

    var isWaiting: Bool { report != nil }

    var touchesTop: Bool { layout.rect.minY <= Self.edgeShare }

    var touchesRight: Bool { layout.rect.maxX >= 1 - Self.edgeShare }

    func isInside(_ local: CGPoint) -> Bool {
        let margin = Self.edgeMargin
        return local.x > margin && local.y > margin && local.x < layout.paneSize.width - margin && local.y < layout.paneSize.height - margin
    }

    mutating func update(_ layout: Layout) {
        guard layout != self.layout else { return }
        self.layout = layout
        isMeasured = false
        if let predicted { origin = predicted }
    }

    mutating func forgetMeasurement() {
        isMeasured = false
    }

    mutating func reported(local: CGPoint, pointer: CGPoint, time: Double) {
        report = isInside(local) ? (local, pointer, time) : nil
    }

    mutating func restingReport(pointer: CGPoint, time: Double) -> CGPoint? {
        guard let report, time - report.time >= Self.restSeconds else { return nil }
        self.report = nil
        guard hypot(pointer.x - report.pointer.x, pointer.y - report.pointer.y) < Self.restDistance else { return nil }
        return report.local
    }

    mutating func measure(_ candidate: CGPoint) -> Bool {
        guard liesInWindow(candidate) else { return false }
        if isMeasured, let origin {
            let change = hypot(origin.x - candidate.x, origin.y - candidate.y)
            guard change >= Self.smallestCorrection, change < Self.largestCorrection else { return false }
        }
        origin = candidate
        isMeasured = true
        if let area {
            chrome = Chrome(top: candidate.y - layout.rect.minY * area.height,
                            right: layout.windowSize.width - (candidate.x - layout.rect.minX * area.width) - area.width)
        }
        return true
    }

    private func liesInWindow(_ origin: CGPoint) -> Bool {
        let slack = Self.largestCorrection
        return origin.x >= -slack && origin.y >= -slack
            && origin.x + layout.paneSize.width <= layout.windowSize.width + slack
            && origin.y + layout.paneSize.height <= layout.windowSize.height + slack
    }

    private var area: CGSize? {
        guard layout.paneSize.width > 1, layout.windowSize.width > 1, layout.rect.width > 0, layout.rect.height > 0 else { return nil }
        return CGSize(width: layout.paneSize.width / layout.rect.width, height: layout.paneSize.height / layout.rect.height)
    }

    private var predicted: CGPoint? {
        guard let chrome, let area else { return nil }
        let left = layout.windowSize.width - chrome.right - area.width
        return CGPoint(x: left + layout.rect.minX * area.width, y: chrome.top + layout.rect.minY * area.height)
    }
}

struct PaneChromeStore {
    let file: URL

    func chrome(for host: String) -> PaneLocator.Chrome? {
        saved[host].flatMap { $0.isPlausible ? $0 : nil }
    }

    func save(_ chrome: PaneLocator.Chrome, for host: String) {
        var all = saved
        guard chrome.isPlausible, all[host] != chrome else { return }
        all[host] = chrome
        try? AtomicFile.write(json: all, to: file)
    }

    private var saved: [String: PaneLocator.Chrome] {
        (try? AtomicFile.read(json: [String: PaneLocator.Chrome].self, from: file)) ?? [:]
    }
}
