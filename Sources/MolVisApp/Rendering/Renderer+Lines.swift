import Metal
import simd

/// Line segments in world space: pairs of end points.
struct LineBuffer {
    let points: MTLBuffer?
    let count: Int
}

/// Matches `LineStyle` in the shaders.
struct LineStyle {
    var color: SIMD4<Float>
    var viewport: SIMD2<Float>
    /// In pixels.
    var width: Float
    /// Smallest radius of a flat atom, in pixels.
    var minimumDisc: Float = 0
}

extension Renderer {
    /// Uploads segments given as pairs of end points.
    func makeLines(_ points: [SIMD3<Float>]) throws -> LineBuffer {
        LineBuffer(points: try makeBuffer(points), count: points.count / 2)
    }

    /// Draws segments with the given width in pixels, by default the scene's. Nothing hides
    /// lines that are on top.
    func drawLines(_ lines: LineBuffer, color: SIMD3<Float>, width: Float? = nil, isOnTop: Bool = false,
                   _ pass: ViewPass) {
        let width = width ?? pass.frame.lineWidth
        if isOnTop { pass.encoder.setDepthStencilState(depthStates.overlay) }
        pass.encoder.setVertexBuffer(lines.points, offset: 0, index: 0)
        drawBoundLines(count: lines.count, color: color, width: width, pass)
        if isOnTop { pass.encoder.setDepthStencilState(depthStates.solid) }
        lineRecorder?.add(lines.points, count: lines.count, color: color, width: width, isOnTop: isOnTop, pass)
    }

    /// For a handful of segments that differ in every frame; Metal copies at most 4 KB.
    func drawLines(_ points: [SIMD3<Float>], color: SIMD3<Float>, width: Float, _ pass: ViewPass) {
        let length = points.count * MemoryLayout<SIMD3<Float>>.stride
        guard length > 0, length <= 4096 else { return }
        pass.encoder.setVertexBytes(points, length: length, index: 0)
        drawBoundLines(count: points.count / 2, color: color, width: width, pass)
        if let lineRecorder {
            let copy = device.makeBuffer(bytes: points, length: length)
            lineRecorder.add(copy, count: points.count / 2, color: color, width: width, isOnTop: false, pass)
        }
    }

    private func drawBoundLines(count: Int, color: SIMD3<Float>, width: Float, _ pass: ViewPass) {
        guard count > 0 else { return }
        var style = LineStyle(color: SIMD4(color, 1), viewport: pass.viewportSize, width: max(width, 0.1))
        pass.encoder.setRenderPipelineState(pass.pipelines.line)
        pass.encoder.setVertexBytes(&style, length: MemoryLayout<LineStyle>.stride, index: 3)
        pass.encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
    }

    /// Three crossing segments along x, y and z that mark a point, or nothing for an
    /// undefined position. The controller picks landmarks with the same end points.
    static func crossLineSegments(_ center: SIMD3<Float>, half: Float) -> [SIMD3<Float>] {
        guard center.isFinite, half.isFinite, half > 0 else { return [] }
        let x = SIMD3<Float>(half, 0, 0), y = SIMD3<Float>(0, half, 0), z = SIMD3<Float>(0, 0, half)
        return [center - x, center + x, center - y, center + y, center - z, center + z]
    }

    /// A cross with shorter diagonals, for the nodes of a k-path.
    static func starMarkerSegments(_ center: SIMD3<Float>, half: Float) -> [SIMD3<Float>] {
        let cross = crossLineSegments(center, half: half)
        guard !cross.isEmpty else { return [] }
        let short = half * 0.45
        let xy = SIMD3<Float>(short, short, 0), xz = SIMD3<Float>(short, 0, short), yz = SIMD3<Float>(0, short, short)
        return cross + [center - xy, center + xy, center - xz, center + xz, center - yz, center + yz]
    }
}
