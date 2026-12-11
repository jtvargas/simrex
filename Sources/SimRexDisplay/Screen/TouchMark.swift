import AppKit
import QuartzCore
import SimRexCore

@MainActor
final class TouchMark {
    nonisolated static let fingertipRadius = 0.045
    nonisolated static let impactHold = 0.06
    nonisolated static let fade = 0.45
    nonisolated static let longestHold = 8.0
    nonisolated static let ringGrowth: CGFloat = 2.6
    nonisolated static let dotShare: CGFloat = 0.62
    nonisolated static let accent = CGColor(srgbRed: 1, green: 0.4, blue: 0.08, alpha: 1)

    let layer = CALayer()
    private(set) var point: UnitPoint
    private(set) var lastSeen = CACurrentMediaTime()
    private(set) var isLifted = false
    private let dot = CALayer()
    private let ring = CALayer()

    init(at point: UnitPoint) {
        self.point = point
        let still: [String: any CAAction] = ["bounds": NSNull(), "position": NSNull(), "cornerRadius": NSNull(), "borderWidth": NSNull(),
                                             "opacity": NSNull(), "transform": NSNull()]
        for each in [layer, dot, ring] { each.actions = still }
        dot.backgroundColor = Self.accent
        dot.borderColor = CGColor(gray: 1, alpha: 1)
        dot.shadowColor = CGColor(gray: 0, alpha: 1)
        dot.shadowOpacity = 0.35
        dot.shadowRadius = 2
        dot.shadowOffset = .zero
        ring.borderColor = Self.accent
        layer.addSublayer(ring)
        layer.addSublayer(dot)
    }

    func move(to point: UnitPoint) {
        self.point = point
        lastSeen = CACurrentMediaTime()
    }

    func place(at center: CGPoint, diameter: CGFloat) {
        layer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        layer.position = center
        let middle = CGPoint(x: diameter / 2, y: diameter / 2)
        ring.bounds = layer.bounds
        ring.position = middle
        ring.cornerRadius = diameter / 2
        ring.borderWidth = max(diameter * 0.07, 1)
        let dotDiameter = diameter * Self.dotShare
        dot.bounds = CGRect(x: 0, y: 0, width: dotDiameter, height: dotDiameter)
        dot.position = middle
        dot.cornerRadius = dotDiameter / 2
        dot.borderWidth = max(dotDiameter * 0.09, 1)
    }

    func lift(then finished: @escaping @MainActor () -> Void) {
        guard !isLifted else { return }
        isLifted = true
        let total = Self.impactHold + Self.fade
        let holdShare = NSNumber(value: Self.impactHold / total)
        let fading = CAKeyframeAnimation(keyPath: "opacity")
        fading.values = [1, 1, 0]
        let growing = CAKeyframeAnimation(keyPath: "transform.scale")
        growing.values = [1, 1, Self.ringGrowth]
        growing.timingFunctions = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeOut)]
        for animation in [fading, growing] {
            animation.keyTimes = [0, holdShare, 1]
            animation.duration = total
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated(finished) }
        layer.add(fading, forKey: "fade")
        ring.add(growing, forKey: "grow")
        CATransaction.commit()
    }
}
