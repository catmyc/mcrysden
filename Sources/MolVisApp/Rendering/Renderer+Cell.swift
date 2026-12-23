import Metal
import simd

/// The frame of the displayed cells, as lines or as rods.
struct CellBuffers {
    let lines: LineBuffer
    /// Corners and edges of the rods, drawn like atoms and bonds.
    let corners: MTLBuffer?
    let colors: MTLBuffer?
    let edges: MTLBuffer?
    let cornerCount: Int
}

extension Renderer {
    private static let cellColor = SIMD3<Float>(0.75, 0.75, 0.75)

    func drawCell(_ pass: ViewPass) throws {
        guard scene.showCellFrame, let box = scene.cellBox else { return }
        let buffers = try cached(\.cell) { try makeCellBuffers(box) }
        guard buffers.lines.count > 0 else { return }
        if scene.cellRodsEnabled {
            try drawCellRods(buffers, pass)
        } else {
            drawLines(buffers.lines, color: Renderer.cellColor, pass)
        }
    }

    /// The rods are as thick as a scaled hydrogen atom, as in XCrySDen.
    private func drawCellRods(_ cell: CellBuffers, _ pass: ViewPass) throws {
        let styles = ElementStyles(overrides: scene.elementOverrides)
        let radius = scene.cellRodFactor * styles.covalentRadius(1)
        guard radius > 0 else { return }
        try drawSticks(atoms: cell.corners, atomCount: cell.cornerCount, colors: cell.colors,
                       bonds: cell.edges, bondCount: cell.lines.count, radius: radius, pass)
    }

    private func makeCellBuffers(_ box: CellBox) throws -> CellBuffers {
        let segments = box.segments()
        var corners: [SIMD4<Float>] = []
        var edges: [SIMD2<UInt32>] = []
        for point in segments { corners.append(SIMD4(point, 0)) }
        for index in stride(from: 0, to: segments.count, by: 2) {
            edges.append(SIMD2(UInt32(index), UInt32(index + 1)))
        }
        let colors = corners.map { _ in SIMD4<Float>(Renderer.cellColor, 1) }
        return CellBuffers(lines: try makeLines(segments), corners: try makeBuffer(corners),
                           colors: try makeBuffer(colors), edges: try makeBuffer(edges), cornerCount: corners.count)
    }
}
