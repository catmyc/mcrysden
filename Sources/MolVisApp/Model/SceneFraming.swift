import Foundation
import simd

/// The camera of a scene that is shown for the first time. This is the only place that
/// decides about it, so the window, the exporters and the thumbnails agree.
extension Scene {
    /// Shows everything that is drawn, from a direction that shows its shape.
    func defaultCamera(perspective: Bool = false) -> Camera {
        let bounds = drawnBounds()
        var camera = Camera()
        camera.perspective = perspective
        camera.center = bounds.center
        camera.rotation = firstDirection(size: bounds.size)
        camera.fit(radius: bounds.radius)
        return camera
    }

    /// A ball around everything that is drawn. Unlike a box, it needs the same room from
    /// every direction, so no corner leaves the picture when the structure is turned.
    func framingSphere() -> (center: SIMD3<Float>, radius: Float) {
        let bounds = drawnBounds()
        return (bounds.center, bounds.radius)
    }

    private func drawnBounds() -> DrawnBounds {
        // The picture shows at least 4 Å of a structure, or a single atom would fill it.
        // Reciprocal space has other units.
        DrawnBounds(drawnParts(), smallestRadius: atoms.isEmpty ? 1e-3 : 2)
    }

    /// Everything that is drawn, as balls: the atoms with their radii, and the corners of
    /// the rest with radius 0.
    private func drawnParts() -> [SIMD4<Float>] {
        var corners: [SIMD3<Float>] = []
        if showCellFrame, let cellBox { corners += cellBox.corners }
        if showIsoSurface, let scalarField { corners += drawnLevels.flatMap(scalarField.corners(beyond:)) }
        if showFermiSurface, let band = fermiSurface?.bands.first { corners += band.corners }
        // The flat styles have neither planes nor molecular surfaces.
        let hasDepth = !displayMode.is2D
        if hasDepth, showColorPlane, let grid2D { corners += grid2D.corners }
        if hasDepth, cell != nil, volumeSlices.contains(where: \.enabled), let scalarField {
            corners += scalarField.corners
        }
        var parts = corners.map { SIMD4<Float>($0, 0) }
        if showBrillouinZone, cell != nil {
            let radius = Float(BZPresentation.fixedDisplayHalfExtent)
            parts.append(SIMD4<Float>(cellBox?.center ?? centroid, radius))
        }
        if hasDepth, molecularSurfaceSettings.enabled { parts += surfaceBalls() }
        // A hidden structure still gives the scale when there is nothing else to see, and so does
        // the grid of a file without atoms.
        if showStructure || parts.isEmpty { parts += atomBalls() }
        if parts.isEmpty, let scalarField { parts = scalarField.corners.map { SIMD4<Float>($0, 0) } }
        return parts
    }

    /// The values at which isosurfaces are drawn: those of the user, or one on each side of zero.
    private var drawnLevels: [Float] {
        guard isoSurfaces.isEmpty else { return isoSurfaces.filter(\.enabled).map { $0.sign * $0.level } }
        return [isoLevel, -isoLevel]
    }

    /// The balls whose outside is the molecular surface.
    private func surfaceBalls() -> [SIMD4<Float>] {
        let probe = max(0, molecularSurfaceSettings.probeRadius)
        return atoms.map { atom in
            let radius = AtomSchemeMetrics.elementVdwRadius(z: atom.atomicNumber, overrides: elementOverrides)
            return SIMD4<Float>(atom.coord, radius + probe)
        }
    }

    private func atomBalls() -> [SIMD4<Float>] {
        displayedAtoms().map { SIMD4<Float>($0.position, drawnRadius(of: atoms[$0.atom].atomicNumber)) }
    }

    /// Radius in Å with which the current style draws an atom; 0 for dots of a fixed size.
    func drawnRadius(of atomicNumber: Int) -> Float {
        switch displayMode {
        case .spaceFill:
            return AtomSchemeMetrics.elementVdwRadius(z: atomicNumber, overrides: elementOverrides)
        case .ballStick, .ballStick2D:
            return atomScale * AtomSchemeMetrics.elementCovalentRadius(z: atomicNumber, overrides: elementOverrides)
        case .wireFrame: return bondRadius
        case .polyhedral: return 0.12   // no ball, but its corner of a polyhedron can be clicked
        case .line2D, .point2D: return 0
        }
    }

    var centroid: SIMD3<Float> {
        guard !atoms.isEmpty else { return .zero }
        let sum = atoms.reduce(SIMD3<Float>.zero) { $0 + $1.coord }
        return sum / Float(atoms.count)
    }

    /// Size of the atoms and grids without their surroundings, for the reach of the fog.
    func boundingSphereRadius() -> Float {
        var points = atoms.map(\.coord)
        if let scalarField { points += scalarField.corners }
        if let band = fermiSurface?.bands.first { points += band.corners }
        let bounds = DrawnBounds(points.map { SIMD4<Float>($0, 0) }, smallestRadius: 0)
        return simd_length(bounds.size) / 2
    }
}

/// The extent of a number of balls.
private struct DrawnBounds {
    private(set) var center = SIMD3<Float>.zero
    private(set) var size = SIMD3<Float>.zero
    /// Of the smallest ball around `center` that holds all others.
    private(set) var radius: Float

    init(_ balls: [SIMD4<Float>], smallestRadius: Float) {
        radius = smallestRadius
        var low = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var high = -low
        for ball in balls where ball.xyz.isFinite {
            low = simd_min(low, ball.xyz - ball.w)
            high = simd_max(high, ball.xyz + ball.w)
        }
        guard low.x <= high.x else { return }
        center = (low + high) / 2
        size = high - low
        for ball in balls where ball.xyz.isFinite {
            radius = max(radius, simd_distance(ball.xyz, center) + ball.w)
        }
    }
}

private extension ScalarField {
    var corners: [SIMD3<Float>] {
        corners(from: .zero, to: SIMD3<Int>(nx, ny, nz) &- 1)
    }

    /// The corners of the part of the grid with all values beyond `level`, as seen from zero.
    /// An isosurface often fills only the middle of its grid. Empty if there is none at this level.
    func corners(beyond level: Float) -> [SIMD3<Float>] {
        let size = SIMD3<Int>(nx, ny, nz)
        // About fifty places along every axis are enough to see where the surface ends.
        let step = pointwiseMax(size / 50, SIMD3<Int>(repeating: 1))
        var low = size
        var high = SIMD3<Int>(repeating: -1)
        var isCrossed = false
        for iz in stride(from: 0, to: nz, by: step.z) {
            for iy in stride(from: 0, to: ny, by: step.y) {
                for ix in stride(from: 0, to: nx, by: step.x) {
                    let value = self.value(ix, iy, iz)
                    guard level < 0 ? value <= level : value >= level else { isCrossed = true; continue }
                    low = pointwiseMin(low, SIMD3<Int>(ix, iy, iz))
                    high = pointwiseMax(high, SIMD3<Int>(ix, iy, iz))
                }
            }
        }
        guard isCrossed, high.x >= 0 else { return [] }
        return corners(from: pointwiseMax(low &- step, .zero), to: pointwiseMin(high &+ step, size &- 1))
    }

    private func corners(from low: SIMD3<Int>, to high: SIMD3<Int>) -> [SIMD3<Float>] {
        [low.x, high.x].flatMap { x in
            [low.y, high.y].flatMap { y in
                [low.z, high.z].map { z in worldPosition(x, y, z) }
            }
        }
    }
}

private extension Grid2D {
    var corners: [SIMD3<Float>] {
        guard vec.count >= 2 else { return [origin] }
        return [origin, origin + vec[0], origin + vec[1], origin + vec[0] + vec[1]]
    }
}
