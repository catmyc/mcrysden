import AppKit
import BandSurfaceRaster
import simd

/// Energy bands over a patch of the reciprocal plane, drawn as coloured sheets in a box. Dragging
/// turns the box; exports and prints keep the direction of view.
final class BandSurfaceView: PlotView {
    var bandSurface: BandSurface? {
        didSet {
            prepared = nil
            needsDisplay = true
        }
    }
    var azimuthDegrees: Float = 30 {
        didSet { needsDisplay = true }
    }
    var elevationDegrees: Float = 24 {
        didSet {
            elevationDegrees = max(-89, min(89, elevationDegrees))
            needsDisplay = true
        }
    }

    private var prepared: Result<BandSurfaceModel, Error>?
    private var isTurning = false

    // MARK: - Turning

    override func mouseDown(with event: NSEvent) { isTurning = true }

    override func mouseDragged(with event: NSEvent) {
        rotate(byDeltaX: Float(event.deltaX), deltaY: Float(event.deltaY))
    }

    /// The sheets are drawn at half the resolution while they turn.
    override func mouseUp(with event: NSEvent) {
        isTurning = false
        needsDisplay = true
    }

    /// Turns the box as if the pointer held its front: the same way as the structure turns.
    /// `dy` grows downwards.
    func rotate(byDeltaX dx: Float, deltaY dy: Float) {
        azimuthDegrees -= dx * 0.5
        elevationDegrees += dy * 0.5
    }

    // MARK: - Drawing

    override func drawPlot(in area: CGRect, theme: PlotTheme, context: CGContext) {
        guard let bandSurface else {
            drawMessage("No band surface", in: area, theme: theme)
            return
        }
        let result = prepared ?? Result { try BandSurfaceModel(bandSurface) }
        prepared = result
        switch result {
        case .success(let model):
            drawModel(model, in: area, theme: theme, context: context)
        case .failure(let error):
            let message = (error as? BandSurfaceModel.Problem)?.message ?? "No band surface"
            drawMessage(message, in: area, theme: theme)
        }
    }

    private func drawModel(_ model: BandSurfaceModel, in area: CGRect, theme: PlotTheme, context: CGContext) {
        let ticks = PlotTicks(from: model.energies.lowerBound, to: model.energies.upperBound, about: 5)
        let widestLabel = ticks.values.map { theme.tick(ticks.label($0)).size.width }.max() ?? 0
        let colorBarWidth: CGFloat = model.bandEnergies == nil ? 0 : 38 + widestLabel
        var free = area.insetBy(dx: 10, dy: 10)
        free.size.width -= colorBarWidth
        guard let frame = makeFrame(model, ticks: ticks, in: free, theme: theme) else { return }

        frame.drawBox(context)
        BandSurfaceRaster(model: model, projection: frame.projection, fermiColor: theme.fermi)
            .draw(in: context, pixelsPerPoint: pixelsPerPoint(in: context))
        frame.drawLabels()
        if let energies = model.bandEnergies {
            let height = min(area.height * 0.62, 380)
            let bar = CGRect(x: area.maxX - colorBarWidth, y: area.midY - height / 2, width: 12, height: height)
            PlotColorBar(rect: bar, range: energies, colormap: .viridis, title: "E", unit: "eV",
                         marked: model.fermiEnergy.map { ($0, "E_{F}") }, theme: theme).draw(in: context)
        }
    }

    /// The largest box whose labels still fit into `area`. The room they need depends on the
    /// direction of view, so the margins grow until nothing sticks out.
    private func makeFrame(_ model: BandSurfaceModel, ticks: PlotTicks, in area: CGRect, theme: PlotTheme) -> BandSurfaceFrame? {
        var box = area
        for _ in 0..<8 {
            guard box.width > 24, box.height > 24 else { return nil }
            let projection = BandSurfaceProjection(model, azimuth: azimuthDegrees, elevation: elevationDegrees, fitting: box)
            let frame = BandSurfaceFrame(model: model, projection: projection, energyTicks: ticks,
                                         isSeenFromAbove: elevationDegrees >= 0, theme: theme)
            let bounds = frame.bounds
            let left = max(0, area.minX - bounds.minX)
            let right = max(0, bounds.maxX - area.maxX)
            let top = max(0, area.minY - bounds.minY)
            let bottom = max(0, bounds.maxY - area.maxY)
            if max(left, right, top, bottom) < 1 { return frame }
            box = CGRect(x: box.minX + left, y: box.minY + top,
                         width: box.width - left - right, height: box.height - top - bottom)
        }
        return nil
    }

    /// The resolution of the sheets, which are the only part made of pixels. More pixels than the
    /// target has give smooth edges.
    private func pixelsPerPoint(in context: CGContext) -> CGFloat {
        let transform = context.userSpaceToDeviceSpaceTransform
        let device = hypot(transform.a, transform.b)
        guard isExporting else { return isTurning ? device : device * 2 }
        // A PDF has no pixels of its own: draw enough for print.
        return context.width == 0 ? 4 * device : 3 * device
    }
}

/// Draws the sheets and the Fermi plane into an image, nearer parts in front of others.
private struct BandSurfaceRaster {
    let model: BandSurfaceModel
    let projection: BandSurfaceProjection
    let fermiColor: NSColor

    func draw(in context: CGContext, pixelsPerPoint: CGFloat) {
        guard !model.sheets.isEmpty || model.fermiEnergy != nil else { return }
        let places = model.corners.flatMap { corner in
            [-model.halfHeight, model.halfHeight].map { projection.place(corner, height: $0) }
        }
        let xs = places.map(\.x)
        let ys = places.map(\.y)
        guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return }
        let rect = CGRect(x: left - 2, y: top - 2, width: right - left + 4, height: bottom - top + 4)
        let most: CGFloat = 12_000_000
        let resolution = min(pixelsPerPoint, sqrt(most / (rect.width * rect.height)))
        guard resolution.isFinite, resolution > 0, let image = image(of: rect, resolution: resolution) else { return }
        context.interpolationQuality = .high
        context.draw(image, in: rect)
    }

    /// The first row of the image is at the bottom, which is where a flipped context puts it.
    private func image(of rect: CGRect, resolution: CGFloat) -> CGImage? {
        let width = Int((rect.width * resolution).rounded(.up))
        let height = Int((rect.height * resolution).rounded(.up))
        guard width > 0, height > 0, width < 16_384, height < 16_384 else { return nil }
        let horizontal = CGFloat(width) / rect.width
        let vertical = CGFloat(height) / rect.height
        let scale = SIMD3<Float>(Float(projection.scale * horizontal), Float(projection.scale * vertical), 1)
        // The rasterizer samples at whole numbers, which are the centres of the pixels.
        let originX = Float((projection.origin.x - rect.minX) * horizontal - 0.5)
        let originY = Float((rect.maxY - projection.origin.y) * vertical - 0.5)
        let origin = SIMD3<Float>(originX, originY, 0)
        func pixel(_ point: SIMD3<Float>) -> SIMD3<Float> { projection.turned(point) * scale + origin }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var depths = [Float](repeating: -.greatestFiniteMagnitude, count: width * height)
        for sheet in model.sheets {
            let places = Self.flattened(sheet.points.lazy.map(pixel), count: sheet.points.count)
            band_surface_raster_grid(&pixels, &depths, Int32(width), Int32(height),
                                     places, sheet.colors, Int32(model.pointsPerSide))
        }
        if let energy = model.fermiEnergy {
            let level = model.height(of: energy)
            let places = Self.flattened(model.corners.lazy.map { pixel(SIMD3($0.x, $0.y, level)) }, count: 4)
            let color = fermiColor.usingColorSpace(.deviceRGB) ?? .red
            band_surface_raster_quad_blended(&pixels, &depths, Int32(width), Int32(height), places,
                                             Float(color.redComponent), Float(color.greenComponent),
                                             Float(color.blueComponent), 0.22, 0)
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func flattened(_ points: some Sequence<SIMD3<Float>>, count: Int) -> [Float] {
        var values: [Float] = []
        values.reserveCapacity(count * 3)
        for point in points {
            values.append(point.x)
            values.append(point.y)
            values.append(point.z)
        }
        return values
    }
}
