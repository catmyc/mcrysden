import AppKit
import simd

/// A scalar field on a plane as colours with contour lines, in the true shape of the plane.
final class ColorPlaneView: PlotView {
    /// Rows of values. Value `[row][column]` lies at `row` steps along the second and `column` steps
    /// along the first edge of the plane.
    var grid: [[Float]]? {
        didSet { needsDisplay = true }
    }
    /// The edges of the plane in Å. Without them, the axes count grid points.
    var physicalSpan: [SIMD3<Float>] = [] {
        didSet { needsDisplay = true }
    }
    var zLabel = "" {
        didSet { needsDisplay = true }
    }
    var colormap: Colormap = .viridis {
        didSet { needsDisplay = true }
    }
    var contourConfig = ContourConfig() {
        didSet { needsDisplay = true }
    }

    override func drawPlot(in area: CGRect, theme: PlotTheme, context: CGContext) {
        guard let grid, let field = PlaneField(grid) else {
            drawMessage(self.grid?.isEmpty ?? true ? "No values on a plane" : "The values on this plane cannot be drawn",
                        in: area, theme: theme)
            return
        }
        let shape = PlaneShape(field: field, edges: physicalSpan)
        let values = Double(field.lowest)...Double(field.highest)
        let levels = contourConfig.enabled
            ? ContourConfig.levels(min: field.lowest, max: field.highest, count: contourConfig.count) : []
        let header = PlotHeader(entries: [], note: zLabel.replacingOccurrences(of: "_", with: " "))
        guard let frame = makeFrame(shape, header: header, in: area, theme: theme) else { return }
        // The plane can be narrow, but its name may use the whole width.
        header.draw(above: CGRect(x: 64, y: frame.rect.minY, width: area.width - 80, height: 0), theme: theme)
        drawColors(field, shape: shape, in: frame, context: context)
        drawContours(field, levels: levels, shape: shape, in: frame, context: context)
        frame.drawAxes()

        let height = min(frame.rect.height, 380)
        let bar = CGRect(x: frame.rect.maxX + 24, y: frame.rect.midY - height / 2 + 8, width: 14, height: height - 16)
        PlotColorBar(rect: bar, range: values, colormap: colormap, title: "", unit: "", lines: levels.map(Double.init),
                     theme: theme).draw(in: context)
    }

    /// Both axes have the same scale, so that angles and lengths are true.
    private func makeFrame(_ shape: PlaneShape, header: PlotHeader, in area: CGRect, theme: PlotTheme) -> PlotFrame? {
        let top = header.height(for: area.width - PlotHeader.sideMargins, theme: theme)
        let free = CGRect(x: 64, y: top, width: area.width - 64 - 110, height: area.height - top - PlotFrame.bottomMargin)
        guard free.width > 30, free.height > 30 else { return nil }
        let width = shape.x.upperBound - shape.x.lowerBound
        let height = shape.y.upperBound - shape.y.lowerBound
        let scale = min(free.width / width, free.height / height)
        let size = CGSize(width: width * scale, height: height * scale)
        guard size.width > 8, size.height > 8 else { return nil }
        let rect = CGRect(x: free.midX - size.width / 2, y: free.midY - size.height / 2, width: size.width, height: size.height)
        return PlotFrame(
            rect: rect,
            x: PlotAxis(range: shape.x, title: shape.isPhysical ? "x" : "Column", unit: shape.unit, length: size.width, spacing: 64),
            y: PlotAxis(range: shape.y, title: shape.isPhysical ? "y" : "Row", unit: shape.unit, length: size.height, spacing: 52),
            theme: theme)
    }

    private func drawColors(_ field: PlaneField, shape: PlaneShape, in frame: PlotFrame, context: CGContext) {
        guard let image = field.image(colormap: colormap) else { return }
        let origin = frame.place(0, 0)
        let across = frame.place(Double(shape.first.x), Double(shape.first.y))
        let up = frame.place(Double(shape.second.x), Double(shape.second.y))
        context.saveGState()
        // Maps the unit square onto the plane. The last row of the field is the first of the image.
        context.concatenate(CGAffineTransform(a: across.x - origin.x, b: across.y - origin.y,
                                              c: up.x - origin.x, d: up.y - origin.y, tx: origin.x, ty: origin.y))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        context.restoreGState()
    }

    /// Light lines on dark colours and dark lines on light ones.
    private func drawContours(_ field: PlaneField, levels: [Float], shape: PlaneShape, in frame: PlotFrame, context: CGContext) {
        context.setLineWidth(0.9)
        context.setLineCap(.round)
        for level in levels {
            let color = colormap.rgb((level - field.lowest) / (field.highest - field.lowest))
            let lightness = simd_dot(color, SIMD3<Float>(0.299, 0.587, 0.114))
            let line = lightness < 0.5 ? NSColor.white.withAlphaComponent(0.75) : NSColor.black.withAlphaComponent(0.6)
            for segment in field.contour(at: level) {
                let ends = segment.map { point -> CGPoint in
                    let place = shape.first * point.x + shape.second * point.y
                    return frame.place(Double(place.x), Double(place.y))
                }
                context.move(to: ends[0])
                context.addLine(to: ends[1])
            }
            context.setStrokeColor(line.cgColor)
            context.strokePath()
        }
    }

    /// Pure marching-squares geometry for one cell: given the four corner values
    /// (tl, tr, br, bl) and an iso level, returns the contour segments as pairs of
    /// points in normalized cell coordinates (u, v in 0...1, starting at tl).
    ///
    /// Crossings are interpolated linearly along the edges. A saddle with four
    /// crossings yields two segments. They are paired by the value of the bilinear
    /// interpolant at its saddle point, which decides correctly for asymmetric
    /// corner values too, where the average of the corners would not.
    static func contourSegments(tl: Float, tr: Float, br: Float, bl: Float, level: Float) -> [[SIMD2<Float>]] {
        func crossing(_ start: Float, _ end: Float) -> Float {
            let difference = end - start
            return abs(difference) < 1e-9 ? 0.5 : (level - start) / difference
        }
        let isBelow = (tl < level, tr < level, br < level, bl < level)
        var points: [SIMD2<Float>] = []
        if isBelow.0 != isBelow.1 { points.append(SIMD2(crossing(tl, tr), 0)) }
        if isBelow.1 != isBelow.2 { points.append(SIMD2(1, crossing(tr, br))) }
        if isBelow.2 != isBelow.3 { points.append(SIMD2(crossing(bl, br), 1)) }
        if isBelow.3 != isBelow.0 { points.append(SIMD2(0, crossing(tl, bl))) }
        if points.count == 2 { return [points] }
        guard points.count == 4 else { return [] }
        // f(u, v) = tl + b u + c v + d u v has its saddle where it takes the value tl - b c / d.
        let b = tr - tl
        let c = bl - tl
        let d = br - tr - bl + tl
        let saddle = abs(d) > 1e-6 ? tl - b * c / d : (tl + tr + bl + br) / 4
        return saddle >= level ? [[points[0], points[1]], [points[2], points[3]]]
            : [[points[0], points[3]], [points[1], points[2]]]
    }
}

/// The plane laid flat: the first edge runs along x, the second keeps its angle and length.
private struct PlaneShape {
    let first: SIMD2<Float>
    let second: SIMD2<Float>
    let isPhysical: Bool

    var unit: String { isPhysical ? "Å" : "" }

    init(field: PlaneField, edges: [SIMD3<Float>]) {
        if edges.count >= 2, edges.prefix(2).allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) {
            let length = simd_length(edges[0])
            let along = length > 0 ? simd_dot(edges[1], edges[0]) / length : 0
            let across = simd_length(edges[1] - edges[0] * (length > 0 ? along / length : 0))
            // Parallel edges do not span a plane.
            if length > 1e-6, across > length * 1e-4 {
                first = SIMD2(length, 0)
                second = SIMD2(along, across)
                isPhysical = true
                return
            }
        }
        first = SIMD2(Float(field.columns - 1), 0)
        second = SIMD2(0, Float(field.rows - 1))
        isPhysical = false
    }

    var x: ClosedRange<Double> {
        let ends = [0, first.x, second.x, first.x + second.x]
        return Double(ends.min() ?? 0)...Double(ends.max() ?? 1)
    }

    var y: ClosedRange<Double> { 0...Double(second.y) }
}

/// The values on a plane.
private struct PlaneField {
    let rows: Int
    let columns: Int
    let lowest: Float
    let highest: Float
    private let values: [Float]

    /// Nil for rows of different lengths, a single row or column, and without any finite value.
    init?(_ grid: [[Float]]) {
        guard let width = grid.first?.count, width > 1, grid.count > 1, grid.allSatisfy({ $0.count == width }) else { return nil }
        values = grid.flatMap { $0 }
        rows = grid.count
        columns = width
        var lowest = Float.infinity
        var highest = -Float.infinity
        for value in values where value.isFinite {
            lowest = min(lowest, value)
            highest = max(highest, value)
        }
        guard lowest <= highest, (highest - lowest).isFinite else { return nil }
        self.lowest = lowest
        self.highest = highest
    }

    private func value(_ row: Int, _ column: Int) -> Float { values[row * columns + column] }

    /// The colours, starting with the last row. Coarse grids are refined between their values, not
    /// between their colours, so that the colours agree with the colour bar. Cells without a finite
    /// value stay transparent.
    func image(colormap: Colormap) -> CGImage? {
        let wide = columns - 1
        let high = rows - 1
        let width = min(2048, wide * max(1, (600 + wide - 1) / wide))
        let height = min(2048, high * max(1, (600 + high - 1) / high))
        let colors = (0...1023).map { colormap.rgb8(Float($0) / 1023) }
        let factor = highest > lowest ? 1023 / (highest - lowest) : 0
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let v = (Float(height - 1 - y) + 0.5) * Float(high) / Float(height)
            let row = min(high - 1, Int(v))
            let down = v - Float(row)
            for x in 0..<width {
                let u = (Float(x) + 0.5) * Float(wide) / Float(width)
                let column = min(wide - 1, Int(u))
                let right = u - Float(column)
                let near = value(row, column) * (1 - right) + value(row, column + 1) * right
                let far = value(row + 1, column) * (1 - right) + value(row + 1, column + 1) * right
                let result = near * (1 - down) + far * down
                guard result.isFinite else { continue }
                let color = colors[factor == 0 ? 512 : min(1023, max(0, Int((result - lowest) * factor)))]
                let start = (y * width + x) * 4
                pixels[start] = color.0
                pixels[start + 1] = color.1
                pixels[start + 2] = color.2
                pixels[start + 3] = 255
            }
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The contour line as segments in shares of the two edges.
    func contour(at level: Float) -> [[SIMD2<Float>]] {
        var segments: [[SIMD2<Float>]] = []
        let size = SIMD2(Float(columns - 1), Float(rows - 1))
        for row in 0..<(rows - 1) {
            for column in 0..<(columns - 1) {
                let tl = value(row, column), tr = value(row, column + 1)
                let bl = value(row + 1, column), br = value(row + 1, column + 1)
                // Most cells lie on one side of the level. A NaN fails both comparisons.
                guard min(min(tl, tr), min(bl, br)) < level, max(max(tl, tr), max(bl, br)) >= level,
                      (tl + tr + bl + br).isFinite else { continue }
                let corner = SIMD2(Float(column), Float(row))
                for segment in ColorPlaneView.contourSegments(tl: tl, tr: tr, br: br, bl: bl, level: level) {
                    segments.append(segment.map { (corner + $0) / size })
                }
            }
            if segments.count > 200_000 { return segments }
        }
        return segments
    }
}
