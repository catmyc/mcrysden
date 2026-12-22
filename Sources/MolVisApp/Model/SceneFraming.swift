import Foundation
import simd

/// Bounds of the displayed content and the camera that frames it. This is the
/// only place that decides default framing, so the window and every exporter agree.
extension Scene {
    var centroid: SIMD3<Float> {
        guard !atoms.isEmpty else { return SIMD3(0,0,0) }
        var sum = SIMD3<Float>.zero
        for a in atoms { sum += a.coord }
        return sum / Float(atoms.count)
    }

    func boundingSphere() -> (center: SIMD3<Float>, radius: Float) {
        let c = centroid
        var r: Float = 0
        for a in atoms { r = max(r, distance(a.coord, c)) }
        return (c, r)
    }

    /// Camera framing sphere that covers BOTH the atoms AND any volumetric grid
    /// (scalar field or Fermi surface). A structure-less file (e.g. a BXSF with
    /// only a Fermi grid) would otherwise frame a zero-radius point at the origin
    /// and the surface would render invisibly tiny. The grid extent is derived
    /// from its span vectors: sample (0,0,0)==origin, (nx,ny,nz)==origin+sum(vec).
    func framingSphere() -> (center: SIMD3<Float>, radius: Float) {
        var minCorner = SIMD3<Float>(repeating: Float.greatestFiniteMagnitude)
        var maxCorner = SIMD3<Float>(repeating: -Float.greatestFiniteMagnitude)
        var hasAny = false
        for a in atoms {
            minCorner = min(minCorner, a.coord); maxCorner = max(maxCorner, a.coord); hasAny = true
        }
        func incorporate(_ o: SIMD3<Float>, _ v: [SIMD3<Float>]) {
            // The grid occupies the parallelepiped whose 8 corners are
            // o + i*v[0] + j*v[1] + k*v[2] for i,j,k in {0,1}. When a span vector has
            // negative components (e.g. RhBulkFcc) the min corner is NOT origin but
            // origin plus the summed negative extents, so accumulate per-axis.
            var mn = o, mx = o
            for corner in [(0,0,0),(1,0,0),(0,1,0),(0,0,1),(1,1,0),(1,0,1),(0,1,1),(1,1,1)] {
                let p0 = o + v[0] * Float(corner.0)
                let p1 = p0 + v[1] * Float(corner.1)
                let p  = p1 + v[2] * Float(corner.2)
                mn = min(mn, p); mx = max(mx, p)
            }
            minCorner = min(minCorner, mn); maxCorner = max(maxCorner, mx); hasAny = true
        }
        if let f = scalarField { incorporate(f.origin, f.vec) }
        if let fs = fermiSurface, let b = fs.bands.first { incorporate(b.origin, b.vec) }
        guard hasAny else { return (SIMD3<Float>.zero, 0) }
        let center = (minCorner + maxCorner) * 0.5
        let radius = distance(maxCorner, minCorner) * 0.5
        return (center, radius)
    }

    /// Camera that frames both atoms AND any volumetric grid, used as the single
    /// The radius of the scene's framing sphere (atoms + any volumetric grid).
    /// Used to compute depth-cueing ranges. Returns 0 for an empty scene.
    func boundingSphereRadius() -> Float { framingSphere().radius }

    /// Camera that frames both atoms AND any volumetric grid, used as the single
    /// source of truth by the live window and both exporters. Atomic scenes are in
    /// Å (floored at 8); reciprocal-space grids (BXSF) span only ~0.2 units, so the
    /// floor would leave the camera way too far and the surface invisibly small — fit
    /// those tightly. This guarantees a structure-less BXSF exports at the framing it
    /// displays as in the GUI.
    func defaultCamera() -> Camera {
        var c = Camera()
        let (cen, r) = framingSphere()
        c.center = cen
        c.distance = atoms.isEmpty ? max(0.5, r * 3) : max(8, r * 3)
        return c
    }
}
