import Foundation
import simd

/// The surface that the center of a probe ball reaches when it rolls over a molecule: the
/// outside of all atoms, with the radius of the ball added to their van der Waals radii.
///
/// It is the zero level of a distance field, so `IsoMesh` can draw it like any isosurface.
enum MolecularSurface {
    /// Distance between grid points in Å. The grid of a large structure is coarser.
    private static let finestSpacing = 0.2
    /// Limits for memory and time.
    private static let maxPoints = 16_000_000.0
    private static let maxUpdates = 1_000_000_000.0

    /// The triangles of the surface, none without atoms. Throws `surfaceTooLarge` when
    /// they would be too many, or when a grid of reasonable size would miss the atoms.
    static func mesh(atoms: [Atom], probeRadius: Float, color: SIMD3<Float>,
                     overrides: [Int: ElementOverride] = [:]) throws -> IsoMesh {
        guard let field = try field(atoms: atoms, probeRadius: probeRadius, overrides: overrides) else { return .empty }
        let mesh = IsoMesh(field: field, isoLevel: 0, color: color)
        guard !mesh.overflow else { throw RenderError.surfaceTooLarge }
        return mesh
    }

    /// How far each grid point lies inside the surface, in Å; negative outside.
    static func field(atoms: [Atom], probeRadius: Float, overrides: [Int: ElementOverride] = [:]) throws -> ScalarField? {
        let balls = atoms.compactMap { atom -> SIMD4<Float>? in
            let radius = AtomSchemeMetrics.elementVdwRadius(z: atom.atomicNumber, overrides: overrides) + max(0, probeRadius)
            guard atom.coord.isFinite, radius.isFinite, radius > 0 else { return nil }
            return SIMD4(atom.coord, radius)
        }
        guard let first = balls.first else { return nil }
        var low = first.xyz, high = first.xyz, smallest = first.w
        for ball in balls {
            low = simd_min(low, ball.xyz - ball.w)
            high = simd_max(high, ball.xyz + ball.w)
            smallest = min(smallest, ball.w)
        }
        guard let grid = Grid(low: low, high: high, balls: balls), 2 * grid.spacing <= smallest else {
            throw RenderError.surfaceTooLarge
        }
        return grid.field(around: balls)
    }

    /// The grid points and how far the field reaches beyond the surface.
    private struct Grid {
        let origin: SIMD3<Float>
        let counts: SIMD3<Int>
        let spacing: Float
        /// Marching cubes looks at the points next to the surface only, so points further
        /// outside need no exact value.
        var margin: Float { 2 * spacing }

        init?(low: SIMD3<Float>, high: SIMD3<Float>, balls: [SIMD4<Float>]) {
            let extent = SIMD3<Double>(high) - SIMD3<Double>(low)
            guard extent.x.isFinite, extent.y.isFinite, extent.z.isFinite else { return nil }
            var step = Grid.finestSpacing(balls)
            func points() -> SIMD3<Double> { (extent / step).rounded(.up) + 5 }
            while points().x * points().y * points().z > maxPoints { step *= 1.1 }
            spacing = Float(step)
            counts = SIMD3(Int(points().x), Int(points().y), Int(points().z))
            origin = low - 2 * Float(step)
        }

        /// Fine enough for a smooth surface, unless that takes too many updates.
        private static func finestSpacing(_ balls: [SIMD4<Float>]) -> Double {
            let volume = balls.reduce(0.0) { sum, ball in
                let reach = Double(ball.w) + 2 * MolecularSurface.finestSpacing
                return sum + 4 / 3 * Double.pi * reach * reach * reach
            }
            return max(MolecularSurface.finestSpacing, cbrt(volume / maxUpdates))
        }

        /// Every ball updates only the points near it. Planes are independent of each
        /// other, so they are filled in parallel.
        func field(around balls: [SIMD4<Float>]) -> ScalarField {
            let planeSize = counts.x * counts.y
            var values = [Float](repeating: -margin, count: planeSize * counts.z)
            values.withUnsafeMutableBufferPointer { values in
                let start = values.baseAddress!
                DispatchQueue.concurrentPerform(iterations: counts.z) { plane in
                    for ball in balls { add(ball, to: start + plane * planeSize, plane: plane) }
                }
            }
            let steps = SIMD3<Float>(SIMD3<Double>(Double(counts.x - 1), Double(counts.y - 1), Double(counts.z - 1)))
            let span = steps * spacing
            return ScalarField(nx: counts.x, ny: counts.y, nz: counts.z, origin: origin,
                               vec: [SIMD3(span.x, 0, 0), SIMD3(0, span.y, 0), SIMD3(0, 0, span.z)],
                               values: values, minValue: -margin, maxValue: balls.map(\.w).max() ?? 0)
        }

        private func add(_ ball: SIMD4<Float>, to values: UnsafeMutablePointer<Float>, plane: Int) {
            let reach = ball.w + margin
            let dz = origin.z + Float(plane) * spacing - ball.z
            let room = reach * reach - dz * dz
            guard room > 0 else { return }
            for row in points(around: ball.y - origin.y, within: room.squareRoot(), count: counts.y) {
                let dy = origin.y + Float(row) * spacing - ball.y
                let rest = room - dy * dy
                guard rest > 0 else { continue }
                let line = values + row * counts.x
                let across = dy * dy + dz * dz
                for column in points(around: ball.x - origin.x, within: rest.squareRoot(), count: counts.x) {
                    let dx = origin.x + Float(column) * spacing - ball.x
                    line[column] = max(line[column], ball.w - (dx * dx + across).squareRoot())
                }
            }
        }

        private func points(around center: Float, within reach: Float, count: Int) -> Range<Int> {
            let first = Int(((center - reach) / spacing).rounded(.up))
            let last = Int(((center + reach) / spacing).rounded(.down))
            return max(0, first)..<max(max(0, first), min(count, last + 1))
        }
    }
}
