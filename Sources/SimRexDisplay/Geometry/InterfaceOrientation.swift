import CoreGraphics
import SimHostKit
import SimRexCore

extension DeviceOrientation {
    init(interface orientation: SimHostKit.Orientation) {
        switch orientation {
        case .portrait: self = .portrait
        case .upsideDown: self = .portraitUpsideDown
        case .landscapeLeft: self = .landscapeLeft
        case .landscapeRight: self = .landscapeRight
        }
    }

    var isLandscape: Bool { self == .landscapeLeft || self == .landscapeRight }

    var heldToShowInterface: SimHostKit.Orientation {
        switch self {
        case .portrait: .portrait
        case .portraitUpsideDown: .upsideDown
        case .landscapeLeft: .landscapeRight
        case .landscapeRight: .landscapeLeft
        }
    }

    var clockwiseDegreesToUpright: CGFloat {
        switch self {
        case .portrait: 0
        case .landscapeLeft: 90
        case .portraitUpsideDown: 180
        case .landscapeRight: -90
        }
    }

    var framebufferEdgeUnderInterfaceBottom: UInt32 {
        switch self {
        case .portrait: 3
        case .landscapeLeft: 4
        case .portraitUpsideDown: 2
        case .landscapeRight: 1
        }
    }

    func framebufferPoint(_ point: UnitPoint) -> CGPoint {
        switch self {
        case .portrait: CGPoint(x: point.x, y: point.y)
        case .landscapeLeft: CGPoint(x: point.y, y: 1 - point.x)
        case .portraitUpsideDown: CGPoint(x: 1 - point.x, y: 1 - point.y)
        case .landscapeRight: CGPoint(x: 1 - point.y, y: point.x)
        }
    }

    func interfacePoint(_ point: CGPoint) -> UnitPoint {
        switch self {
        case .portrait: UnitPoint(x: point.x, y: point.y)
        case .landscapeLeft: UnitPoint(x: 1 - point.y, y: point.x)
        case .portraitUpsideDown: UnitPoint(x: 1 - point.x, y: 1 - point.y)
        case .landscapeRight: UnitPoint(x: point.y, y: 1 - point.x)
        }
    }
}

enum HomeGesture {
    static let startsBelow = 0.93

    static func edge(forTouchStartingAt point: UnitPoint, interface: DeviceOrientation) -> UInt32 {
        point.y >= startsBelow ? interface.framebufferEdgeUnderInterfaceBottom : 0
    }
}
