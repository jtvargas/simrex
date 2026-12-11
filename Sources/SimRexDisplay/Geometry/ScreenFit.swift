import CoreGraphics
import SimRexCore

struct ScreenFit: Equatable {
    let view: CGSize
    let framebuffer: CGSize
    let orientation: DeviceOrientation

    var uprightSize: CGSize {
        orientation.isLandscape ? CGSize(width: framebuffer.height, height: framebuffer.width) : framebuffer
    }

    var scale: CGFloat {
        let upright = uprightSize
        guard upright.width > 0, upright.height > 0, view.width > 0, view.height > 0 else { return 0 }
        return min(view.width / upright.width, view.height / upright.height)
    }

    var layerBounds: CGRect {
        CGRect(x: 0, y: 0, width: framebuffer.width * scale, height: framebuffer.height * scale)
    }

    var center: CGPoint {
        CGPoint(x: view.width / 2, y: view.height / 2)
    }

    var screenRect: CGRect {
        let upright = uprightSize
        let size = CGSize(width: upright.width * scale, height: upright.height * scale)
        return CGRect(x: (view.width - size.width) / 2, y: (view.height - size.height) / 2, width: size.width, height: size.height)
    }

    func interfacePoint(at viewPoint: CGPoint) -> UnitPoint? {
        let rect = screenRect
        guard rect.width > 0, rect.height > 0, rect.contains(viewPoint) else { return nil }
        return UnitPoint(x: (viewPoint.x - rect.minX) / rect.width, y: (viewPoint.y - rect.minY) / rect.height)
    }

    func nearestInterfacePoint(to viewPoint: CGPoint) -> UnitPoint? {
        let rect = screenRect
        guard rect.width > 0, rect.height > 0 else { return nil }
        return UnitPoint(x: (viewPoint.x - rect.minX) / rect.width, y: (viewPoint.y - rect.minY) / rect.height).clamped
    }

    func viewPoint(for point: UnitPoint) -> CGPoint {
        let rect = screenRect
        return CGPoint(x: rect.minX + point.x * rect.width, y: rect.minY + point.y * rect.height)
    }

    func layerPoint(for point: UnitPoint) -> CGPoint {
        let place = orientation.framebufferPoint(point)
        let bounds = layerBounds
        return CGPoint(x: place.x * bounds.width, y: place.y * bounds.height)
    }
}
