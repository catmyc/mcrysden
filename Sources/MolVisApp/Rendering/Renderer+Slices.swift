import Metal
import simd

/// A picture placed in the scene.
struct TexturedQuad {
    let image: MTLTexture
    /// Corners in the order of the rows and columns of the picture: first row left
    /// and right, last row left and right.
    let corners: [SIMD4<Float>]

    /// Covers the parallelogram that `columns` and `rows` span at `origin`.
    init(image: MTLTexture, origin: SIMD3<Float>, columns: SIMD3<Float>, rows: SIMD3<Float>) {
        self.image = image
        corners = [origin, origin + columns, origin + rows, origin + columns + rows].map { SIMD4($0, 1) }
    }
}

struct ColorPlaneBuffers {
    /// nil when the grid is empty.
    let quad: TexturedQuad?
    let contours: LineBuffer
}

/// Slices through a volume and the plane of a two-dimensional grid.
extension Renderer {
    // MARK: Drawing

    func drawVolumeSlices(_ pass: ViewPass) throws {
        guard !scene.displayMode.is2D, let field = scene.scalarField, !scene.volumeSlices.isEmpty else { return }
        let slices = try cached(\.volumeSlices) { try makeVolumeSlices(field) }
        slices.forEach { draw($0, pass) }
    }

    func drawColorPlane(_ pass: ViewPass) throws {
        guard !scene.displayMode.is2D, let grid = scene.grid2D, scene.showColorPlane else { return }
        let plane = try cached(\.colorPlane) { try makeColorPlane(grid) }
        guard let quad = plane.quad else { return }
        // The contours lie in the plane. Moving the plane back by the depth it gains
        // over the width of a line keeps them from sinking into it.
        pass.encoder.setDepthBias(4, slopeScale: scene.lineWidth + 1, clamp: 0)
        draw(quad, pass)
        pass.encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
        drawLines(plane.contours, color: SIMD3(1, 1, 1), pass)
    }

    private func draw(_ quad: TexturedQuad, _ pass: ViewPass) {
        let encoder = pass.encoder
        encoder.setRenderPipelineState(pass.pipelines.quad)
        encoder.setVertexBytes(quad.corners, length: quad.corners.count * MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setFragmentTexture(quad.image, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    // MARK: Volume slices

    /// Planes that miss the volume or are not defined are left out.
    private func makeVolumeSlices(_ field: ScalarField) throws -> [TexturedQuad] {
        guard let cell = scene.cell else { return [] }
        return try scene.volumeSlices.filter(\.enabled).compactMap { slice in
            guard let plane = SlicePlane.fromFractional(h: slice.h, k: slice.k, l: slice.l,
                                                        distance: slice.distance, cell: cell),
                  let sampled = FieldSlice.sample(field: field, plane: plane, resolution: 96),
                  sampled.cols > 1, sampled.rows > 1 else { return nil }
            let pixels = Renderer.sliceTextureBytes(values: sampled.values, mask: sampled.mask,
                                                    minValue: sampled.minValue, maxValue: sampled.maxValue,
                                                    colormap: scene.colorPlaneColormap)
            let image = try makeTexture(pixels, width: sampled.cols, height: sampled.rows)
            return TexturedQuad(image: image, origin: sampled.origin,
                                columns: sampled.vec[0] * Float(sampled.cols - 1),
                                rows: sampled.vec[1] * Float(sampled.rows - 1))
        }
    }

    /// RGBA pixels of a sampled slice. Samples outside the volume are transparent.
    static func sliceTextureBytes(values: [Float], mask: [Bool]?, minValue: Float,
                                  maxValue: Float, colormap: Colormap) -> [UInt8] {
        let range = maxValue - minValue
        return values.indices.flatMap { index -> [UInt8] in
            // A constant field has a single color.
            let place = range > 1e-9 ? (values[index] - minValue) / range : minValue
            let (red, green, blue) = colormap.rgb8(place)
            return [red, green, blue, mask?[index] ?? true ? 255 : 0]
        }
    }

    // MARK: Colour plane

    private func makeColorPlane(_ grid: Grid2D) throws -> ColorPlaneBuffers {
        guard grid.cols > 1, grid.rows > 1, grid.vec.count > 1 else {
            return ColorPlaneBuffers(quad: nil, contours: LineBuffer(points: nil, count: 0))
        }
        let pixels = Renderer.colorPlaneTextureBytes(grid: grid, colormap: scene.colorPlaneColormap)
        let image = try makeTexture(pixels, width: grid.cols, height: grid.rows)
        let quad = TexturedQuad(image: image, origin: grid.origin, columns: grid.vec[0], rows: grid.vec[1])
        let contours = scene.colorPlaneContourEnabled ? contourSegments(grid) : []
        return ColorPlaneBuffers(quad: quad, contours: try makeLines(contours))
    }

    /// RGBA pixels of a grid, one per value.
    static func colorPlaneTextureBytes(grid: Grid2D, colormap: Colormap) -> [UInt8] {
        sliceTextureBytes(values: grid.values.flatMap { $0 }, mask: nil,
                          minValue: grid.minValue, maxValue: grid.maxValue, colormap: colormap)
    }

    /// Contour lines in the plane of the grid, or none when there are too many to read.
    private func contourSegments(_ grid: Grid2D) -> [SIMD3<Float>] {
        let limit = 200_000
        let levels = ContourConfig.levels(min: grid.minValue, max: grid.maxValue, count: scene.colorPlaneContourCount)
        let columnStep = grid.vec[0] / Float(grid.cols - 1)
        let rowStep = grid.vec[1] / Float(grid.rows - 1)
        var points: [SIMD3<Float>] = []
        for row in 0..<(grid.rows - 1) {
            let upper = grid.values[row], lower = grid.values[row + 1]
            for column in 0..<(grid.cols - 1) {
                let corner = grid.origin + columnStep * Float(column) + rowStep * Float(row)
                for level in levels {
                    let segments = ColorPlaneView.contourSegments(tl: upper[column], tr: upper[column + 1],
                                                                  br: lower[column + 1], bl: lower[column], level: level)
                    for point in segments.joined() {
                        points.append(corner + columnStep * Float(point.x) + rowStep * Float(point.y))
                    }
                }
            }
            if points.count > 2 * limit { return [] }
        }
        return points
    }

    // MARK: Textures

    /// An image from RGBA pixels.
    func makeTexture(_ pixels: [UInt8], width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width,
                                                                  height: height, mipmapped: false)
        guard pixels.count == width * height * 4,
              let texture = device.makeTexture(descriptor: descriptor) else { throw RenderError.makeTexture }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: pixels, bytesPerRow: width * 4)
        return texture
    }
}
