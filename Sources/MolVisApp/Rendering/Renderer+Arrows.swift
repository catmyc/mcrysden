import AppKit
import Metal
import MetalKit
import simd

/// Force, displacement and trajectory overlays.
extension Renderer {
    // MARK: - Force arrows

    /// Draw an arrow per atom along its parsed force vector (eV/Å), scaled by
    /// `scene.forceScale` into an Å length. Shaft is a world-space line from the
    /// atom to atom+force; the head is a short barbed fork at the tip, all drawn
    /// through the existing line pipeline. Gated on `scene.forceSet` presence and
    /// the `showForces` toggle, so files without forces draw nothing.
    @discardableResult
    func drawForceArrows(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        guard scene.forceSet != nil, scene.showForces else { return true }
        let atoms = scene.atoms
        guard !atoms.isEmpty else { return true }
        var verts: [SIMD3<Float>] = []
        verts.reserveCapacity(atoms.count * 8)
        let scale = scene.forceScale
        let headFrac: Float = 0.18
        let headSpread: Float = 0.5
        for a in atoms {
            guard let f = a.force else { continue }
            let flen = length(f)
            guard flen > 1e-6 else { continue }
            let start = a.coord
            let tip = start + f * scale
            verts.append(start); verts.append(tip)
            let dir = f / flen
            let perp = makePerpendicular(dir)
            let side = simd_length(f) * scale * headFrac
            let back = tip - dir * side
            let left = back + perp * side * headSpread
            let right = back - perp * side * headSpread
            verts.append(tip); verts.append(left)
            verts.append(tip); verts.append(right)
        }
        if verts.isEmpty { return true }
        return drawLineBuffer(verts, color: SIMD3<Float>(1.0, 0.55, 0.1), enc: enc, frameBuffer: frameBuffer)
    }

    /// A unit vector perpendicular to `d` (assumed unit-length).
    func makePerpendicular(_ d: SIMD3<Float>) -> SIMD3<Float> {
        let cand = abs(d.x) < 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0)
        return normalize(cand - d * simd_dot(cand, d))
    }

    // MARK: - Comparison displacement arrows

    /// Runtime-only displacement arrows from a two-structure comparison,
    /// installed by the controller (never persisted). Each entry draws an arrow
    /// from `start` to `start + vector` at 1:1 scale in Å, using the shared line
    /// pipeline. Gated on the controller-set toggle so structures without a
    /// comparison draw nothing.
    @discardableResult
    func drawDisplacementArrows(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        guard showDisplacementArrows, !displacementArrows.isEmpty else { return true }
        var verts: [SIMD3<Float>] = []
        verts.reserveCapacity(displacementArrows.count * 8)
        let headFrac: Float = 0.18
        let headSpread: Float = 0.5
        for arrow in displacementArrows {
            let start = arrow.start
            let vector = arrow.vector
            guard start.isFinite, vector.isFinite else { continue }
            let length = simd_length(vector)
            guard length > 1e-6, length.isFinite else { continue }
            let tip = start + vector
            verts.append(start); verts.append(tip)
            let dir = vector / length
            let perp = makePerpendicular(dir)
            let side = length * headFrac
            let back = tip - dir * side
            let left = back + perp * side * headSpread
            let right = back - perp * side * headSpread
            verts.append(tip); verts.append(left)
            verts.append(tip); verts.append(right)
        }
        if verts.isEmpty { return true }
        return drawLineBuffer(verts, color: SIMD3<Float>(1.0, 0.2, 0.9), enc: enc, frameBuffer: frameBuffer)
    }

    /// Runtime-only trajectory trail: draws consecutive pairs of `trajectoryTrails`
    /// vertices as thin magenta line segments using the shared line pipeline.
    /// Gated on `showTrajectoryTrails` and non-empty vertices; non-finite
    /// vertices are skipped. Mirrors the displacement-arrow draw path.
    @discardableResult
    func drawTrajectoryTrails(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        guard showTrajectoryTrails, !trajectoryTrails.isEmpty else { return true }
        var verts: [SIMD3<Float>] = []
        let count = trajectoryTrails.count
        guard count >= 2 else { return true }
        var prev = trajectoryTrails[0]
        for i in 1..<count {
            let cur = trajectoryTrails[i]
            if prev.isFinite && cur.isFinite {
                verts.append(prev); verts.append(cur)
            }
            prev = cur
        }
        if verts.isEmpty { return true }
        return drawLineBuffer(verts, color: SIMD3<Float>(1.0, 0.2, 0.9), enc: enc, frameBuffer: frameBuffer)
    }
}
