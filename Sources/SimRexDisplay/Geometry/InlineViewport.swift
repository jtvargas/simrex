import CoreGraphics
import SimRexCore

package struct InlineViewport: Equatable, Sendable {
    let columns: Int
    let bodyRows: Int
    let size: CGSize

    package init?(columns: Int, rows: Int, pixelWidth: Int, pixelHeight: Int, reservedRows: Int) {
        guard columns > 0, rows > reservedRows, reservedRows >= 0, pixelWidth >= columns, pixelHeight >= rows,
              pixelWidth <= UInt16.max, pixelHeight <= UInt16.max else { return nil }
        self.columns = columns
        bodyRows = rows - reservedRows
        size = CGSize(width: CGFloat(pixelWidth), height: CGFloat(pixelHeight) * CGFloat(bodyRows) / CGFloat(rows))
    }
}

struct InlinePlacement: Sendable {
    struct Axis: Sendable {
        let margin: Int
        let cells: Int
        let pixels: Int
        let inset: Int
        let content: Int
        let origin: CGFloat
        let length: CGFloat

        init(cells total: Int, extent: CGFloat, fitted: CGFloat, sampleScale: CGFloat) {
            let cell = extent / CGFloat(total)
            margin = min((total - 1) / 2, max(0, Int((extent - fitted) / (2 * cell))))
            cells = total - 2 * margin
            let span = CGFloat(cells) * cell
            pixels = max(1, Int((span * sampleScale).rounded()))
            content = min(pixels, max(1, Int((fitted * sampleScale).rounded())))
            inset = (pixels - content) / 2
            let step = span / CGFloat(pixels)
            origin = CGFloat(margin) * cell + CGFloat(inset) * step
            length = CGFloat(content) * step
        }
    }

    let x: Axis
    let y: Axis
    let orientation: DeviceOrientation
    let screen: CGRect

    init(viewport: InlineViewport, framebuffer: CGSize, orientation: DeviceOrientation) {
        let fit = ScreenFit(view: viewport.size, framebuffer: framebuffer, orientation: orientation)
        let rect = fit.screenRect
        let scale = 1 / max(1, fit.scale)
        x = Axis(cells: viewport.columns, extent: viewport.size.width, fitted: rect.width, sampleScale: scale)
        y = Axis(cells: viewport.bodyRows, extent: viewport.size.height, fitted: rect.height, sampleScale: scale)
        self.orientation = orientation
        screen = CGRect(x: x.origin, y: y.origin, width: x.length, height: y.length)
    }

    func locate(_ point: CGPoint) -> (inside: UnitPoint?, nearest: UnitPoint) {
        let unit = UnitPoint(x: (point.x - screen.minX) / screen.width, y: (point.y - screen.minY) / screen.height).clamped
        return (screen.contains(point) ? unit : nil, unit)
    }
}
