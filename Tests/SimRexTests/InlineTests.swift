import Accelerate
import CoreGraphics
import SimRexCore
import Testing
@testable import SimRexDisplay

@Suite struct InlineTests {
    @Test func marginsAndFooterAreOutsideTheImageButDragsClampAtTheEdges() throws {
        let viewport = try #require(InlineViewport(columns: 80, rows: 24, pixelWidth: 800, pixelHeight: 480, reservedRows: 4))
        let layout = InlinePlacement(viewport: viewport, framebuffer: CGSize(width: 201, height: 400), orientation: .portrait)
        #expect(layout.x.margin == 29 && layout.x.cells == 22)
        #expect(layout.y.margin == 0 && layout.y.cells == 20)
        #expect(layout.locate(CGPoint(x: 298, y: 200)).inside == nil)
        #expect(layout.locate(CGPoint(x: 299, y: 200)).inside == UnitPoint(x: 0, y: 0.5))
        #expect(layout.locate(CGPoint(x: 499, y: 399)).inside != nil)
        #expect(layout.locate(CGPoint(x: 500, y: 399)).inside == nil)
        #expect(layout.locate(CGPoint(x: 400, y: 400)).inside == nil)
        #expect(layout.locate(CGPoint(x: 510, y: 430)).nearest == UnitPoint(x: 1, y: 1))
    }

    @Test func landscapeScalesBeforeRotationAndStaysCentredAboveTheFooter() throws {
        let viewport = try #require(InlineViewport(columns: 87, rows: 54, pixelWidth: 870, pixelHeight: 1080, reservedRows: 4))
        let layout = InlinePlacement(viewport: viewport, framebuffer: CGSize(width: 1200, height: 2610), orientation: .landscapeLeft)
        #expect(layout.x.content == 870 && layout.y.content == 400)
        #expect(layout.locate(CGPoint(x: 435, y: 500)).inside == UnitPoint(x: 0.5, y: 0.5))
        #expect(layout.locate(CGPoint(x: 435, y: 299)).inside == nil)
        #expect(layout.locate(CGPoint(x: 435, y: 700)).inside == nil)
        #expect(InlineViewport(columns: 87, rows: 4, pixelWidth: 870, pixelHeight: 80, reservedRows: 4) == nil)
    }

    @Test(arguments: DeviceOrientation.allCases)
    func pitchedBGRASurfaceTurnsUprightWithOpaqueColors(orientation: DeviceOrientation) throws {
        let expected: [UInt8] = switch orientation {
        case .portrait: [1, 2, 3, 4, 5, 6]
        case .landscapeLeft: [5, 3, 1, 6, 4, 2]
        case .portraitUpsideDown: [6, 5, 4, 3, 2, 1]
        case .landscapeRight: [2, 4, 6, 1, 3, 5]
        }
        let w = orientation.isLandscape ? 3 : 2, h = orientation.isLandscape ? 2 : 3
        let viewport = try #require(InlineViewport(columns: w, rows: h, pixelWidth: w, pixelHeight: h, reservedRows: 0))
        let placement = InlinePlacement(viewport: viewport, framebuffer: CGSize(width: 2, height: 3), orientation: orientation)
        let pitched: [UInt8] = [1, 2, 0, 3, 4, 0, 5, 6, 0]
        var bgra: [UInt8] = pitched.flatMap { [31, 29, $0, 0] }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let converted = bgra.withUnsafeMutableBytes { source in
            let input = vImage_Buffer(data: source.baseAddress, height: 3, width: 2, rowBytes: 12)
            return rgba.withUnsafeMutableBytes { target in
                InlineRasterizer().convert(input, placement: placement, pixels: target.baseAddress!)
            }
        }
        #expect(converted)
        #expect(rgba == expected.flatMap { [$0, 29, 31, 255] })
    }
}
