import Accelerate
import CoreGraphics
import IOSurface
import SimRexCore

struct InlineTouch: Sendable {
    let client: String
    let point: UnitPoint
    let lift: Double

    var end: Double { lift + TouchMark.impactHold + TouchMark.fade }

    func draw(in context: CGContext, width: CGFloat, height: CGFloat, now: Double) {
        let progress = max(0, min(1, (now - lift - TouchMark.impactHold) / TouchMark.fade))
        let radius = min(width, height) * TouchMark.fingertipRadius
        let dot = radius * TouchMark.dotShare
        let ring = radius * (1 + (TouchMark.ringGrowth - 1) * progress * (2 - progress))
        let x = width * point.x, y = height * point.y
        context.setAlpha(1 - progress)
        context.setStrokeColor(TouchMark.accent)
        context.setLineWidth(max(1, ring * 0.14))
        context.strokeEllipse(in: CGRect(x: x - ring, y: y - ring, width: 2 * ring, height: 2 * ring))
        context.setFillColor(TouchMark.accent)
        context.setStrokeColor(gray: 1, alpha: 1)
        context.setLineWidth(max(1, dot * 0.18))
        context.addEllipse(in: CGRect(x: x - dot, y: y - dot, width: 2 * dot, height: 2 * dot))
        context.drawPath(using: .fillStroke)
    }
}

final class InlineRasterizer: @unchecked Sendable {
    private final class Scratch {
        private var address: UnsafeMutableRawPointer?
        private var capacity = 0

        deinit { address?.deallocate() }

        func reserve(_ bytes: Int) -> UnsafeMutableRawPointer? {
            if capacity < bytes {
                address?.deallocate()
                address = .allocate(byteCount: bytes, alignment: 64)
                capacity = bytes
            }
            return address
        }
    }

    private let scaled = Scratch()
    private let temporary = Scratch()
    private var scaleSource = CGSize.zero
    private var scaleTarget = CGSize.zero
    private var temporaryBytes = 0
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    func draw(_ surface: IOSurfaceRef, into image: KittyImage, touches: [InlineTouch], now: Double) -> Bool {
        guard IOSurfaceGetPixelFormat(surface) == 0x4247_5241, IOSurfaceLock(surface, .readOnly, nil) == KERN_SUCCESS else { return false }
        let source = vImage_Buffer(data: IOSurfaceGetBaseAddress(surface), height: UInt(IOSurfaceGetHeight(surface)),
                                   width: UInt(IOSurfaceGetWidth(surface)), rowBytes: IOSurfaceGetBytesPerRow(surface))
        let placement = image.placement
        let result = convert(source, placement: placement, pixels: image.pixels)
        IOSurfaceUnlock(surface, .readOnly, nil)
        guard result, !touches.isEmpty else { return result }
        let x = placement.x, y = placement.y
        guard let context = CGContext(data: image.pixels, width: x.pixels, height: y.pixels, bitsPerComponent: 8, bytesPerRow: x.pixels * 4,
                                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        // Match the framebuffer's top-left origin, including asymmetric padding.
        context.translateBy(x: CGFloat(x.inset), y: CGFloat(y.pixels - y.inset))
        context.scaleBy(x: 1, y: -1)
        context.clip(to: CGRect(x: 0, y: 0, width: x.content, height: y.content))
        for touch in touches { touch.draw(in: context, width: CGFloat(x.content), height: CGFloat(y.content), now: now) }
        return true
    }

    func convert(_ source: vImage_Buffer, placement: InlinePlacement, pixels: UnsafeMutableRawPointer) -> Bool {
        let x = placement.x, y = placement.y
        let orientation = placement.orientation
        var output = vImage_Buffer(data: pixels.advanced(by: 4 * (y.inset * x.pixels + x.inset)),
                                   height: UInt(y.content), width: UInt(x.content), rowBytes: 4 * x.pixels)
        let width = orientation.isLandscape ? output.height : output.width
        let height = orientation.isLandscape ? output.width : output.height
        var input = source
        if input.width != width || input.height != height {
            var reduced = output
            if orientation != .portrait {
                let rowBytes = Int(width) * 4
                reduced = vImage_Buffer(data: scaled.reserve(rowBytes * Int(height)), height: height, width: width, rowBytes: rowBytes)
            }
            let from = CGSize(width: Int(input.width), height: Int(input.height))
            let to = CGSize(width: Int(width), height: Int(height))
            if from != scaleSource || to != scaleTarget {
                temporaryBytes = vImageScale_ARGB8888(&input, &reduced, nil, vImage_Flags(kvImageGetTempBufferSize))
                guard temporaryBytes >= 0 else { return false }
                scaleSource = from
                scaleTarget = to
            }
            guard vImageScale_ARGB8888(&input, &reduced, temporary.reserve(temporaryBytes), 0) == kvImageNoError else { return false }
            input = reduced
        }
        if orientation != .portrait {
            let turn: UInt8 = switch orientation {
            case .portrait: 0
            case .landscapeLeft: UInt8(kRotate90DegreesClockwise)
            case .portraitUpsideDown: UInt8(kRotate180DegreesClockwise)
            case .landscapeRight: UInt8(kRotate270DegreesClockwise)
            }
            guard vImageRotate90_ARGB8888(&input, &output, turn, [0, 0, 0, 0], 0) == kvImageNoError else { return false }
            input = output
        }
        return vImagePermuteChannelsWithMaskedInsert_ARGB8888(&input, &output, [2, 1, 0, 3], 1, [0, 0, 0, 255], 0) == kvImageNoError
    }
}
