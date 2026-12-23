import Metal
import simd

/// Force, displacement and trajectory overlays.
extension Renderer {
    private static let trailColor = SIMD3<Float>(1.0, 0.2, 0.9)

    /// One arrow per atom along its force, scaled from eV/Å to a length in Å.
    func drawForceArrows(_ pass: ViewPass) throws {
        guard scene.forceSet != nil, scene.showForces else { return }
        let lines = try cached(\.forceArrows) {
            let arrows = try structureBuffers().shown.map { item -> [SIMD3<Float>] in
                let force = scene.atoms[item.atom].force ?? .zero
                return Renderer.arrowSegments(from: item.position, along: force * scene.forceScale)
            }
            return try makeLines(arrows.flatMap { $0 })
        }
        drawLines(lines, color: SIMD3(1.0, 0.55, 0.1), pass)
    }

    func drawDisplacementArrows(_ pass: ViewPass) throws {
        guard showDisplacementArrows, !displacementArrows.isEmpty else { return }
        let lines = try cached(\.displacementArrows) {
            try makeLines(displacementArrows.flatMap { Renderer.arrowSegments(from: $0.start, along: $0.vector) })
        }
        drawLines(lines, color: Renderer.trailColor, pass)
    }

    /// Joins consecutive points; an undefined point interrupts the trail.
    func drawTrajectoryTrails(_ pass: ViewPass) throws {
        guard showTrajectoryTrails, trajectoryTrails.count > 1 else { return }
        let lines = try cached(\.trails) {
            var segments: [SIMD3<Float>] = []
            for (from, to) in zip(trajectoryTrails, trajectoryTrails.dropFirst()) where from.isFinite && to.isFinite {
                segments += [from, to]
            }
            return try makeLines(segments)
        }
        drawLines(lines, color: Renderer.trailColor, pass)
    }

    /// Shaft and barbs of an arrow, or nothing when it is too short to have a direction.
    static func arrowSegments(from start: SIMD3<Float>, along vector: SIMD3<Float>) -> [SIMD3<Float>] {
        let length = simd_length(vector)
        guard start.isFinite, length.isFinite, length > 1e-6 else { return [] }
        let direction = vector / length
        let reference = abs(direction.x) < 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
        let sideways = normalize(reference - direction * simd_dot(reference, direction))
        let tip = start + vector
        let headLength = length * 0.18
        let back = tip - direction * headLength
        let spread = sideways * headLength * 0.5
        return [start, tip, tip, back + spread, tip, back - spread]
    }
}
