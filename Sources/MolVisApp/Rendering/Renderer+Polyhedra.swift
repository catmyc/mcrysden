import AppKit
import Metal
import MetalKit
import simd

/// Coordination polyhedra display mode.
extension Renderer {
    // MARK: - Polyhedral display mode (convex Voronoi-like cells)

    /// Build the neighbor coordinate list for every atom from `scene.bonds`,
    /// sorted nearest-first (polyhedronFaces clamps to its limit on a
    /// first-come basis, so the closest neighbors win).
    func buildNeighborCoords() -> [[SIMD3<Float>]] {
        let atoms = scene.atoms
        var neigh: [[SIMD3<Float>]] = Array(repeating: [], count: atoms.count)
        for b in scene.bonds {
            guard b.i >= 0, b.i < atoms.count, b.j >= 0, b.j < atoms.count else { continue }
            guard let d = displayedBondDisplacement(b) else { continue }
            let ci = atoms[b.i].coord, cj = atoms[b.j].coord
            neigh[b.i].append(ci + d)
            neigh[b.j].append(cj - d)
        }
        for i in 0..<neigh.count {
            let c = atoms[i].coord
            neigh[i].sort { length($0 - c) < length($1 - c) }
        }
        return neigh
    }

    /// Polyhedral mode: for each atom with >=3 neighbors, intersect the
    /// perpendicular-bisector half-spaces to build a convex cell and render it
    /// as flat-shaded triangles through the lit polyhedron pipeline. Atoms with
    /// too few neighbors (termini) are skipped — the surrounding cells expand to
    /// fill the gap. Caches vertex buffer across camera-only frames.
    @discardableResult
    func drawPolyhedral(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        let atoms = scene.atoms
        guard atoms.count > 1 else { return true }
        let key = (atoms: atoms, bonds: scene.bonds, selected: scene.selectedAtoms,
                   coordinationNumbers: coordinationNumbers,
                   showCoordinationColors: showCoordinationColors,
                   atomColorScheme: scene.atomColorScheme,
                   atomScale: scene.atomScale,
                   elementOverridesFP: elementOverridesFingerprint())
        if let pk = cachedPolyKey,
           pk.selected == key.selected,
           pk.coordinationNumbers == key.coordinationNumbers,
           pk.showCoordinationColors == key.showCoordinationColors,
           pk.atomColorScheme == key.atomColorScheme,
           pk.atomScale == key.atomScale,
           pk.elementOverridesFP == key.elementOverridesFP,
           pk.atoms.count == key.atoms.count, zip(pk.atoms, key.atoms).allSatisfy({ $0.coord == $1.coord && $0.atomicNumber == $1.atomicNumber }),
           pk.bonds == key.bonds {
            // cache hit (possibly an empty mesh). Draw only if geometry is present.
            if cachedPolyVertexCount > 0, let cachedPolyBuffer {
                enc.setRenderPipelineState(polyPipeline)
                enc.setVertexBuffer(cachedPolyBuffer, offset: 0, index: 0)
                enc.setVertexBuffer(frameBuffer, offset: 0, index: 2)
                enc.setFragmentBuffer(frameBuffer, offset: 0, index: 2)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: cachedPolyVertexCount)
            }
            return true
        }
        let neigh = buildNeighborCoords()
        let selected = Set(scene.selectedAtoms)

        struct V { var x: Float; var y: Float; var z: Float; var nx: Float; var ny: Float; var nz: Float; var r: Float; var g: Float; var b: Float }
        var verts: [V] = []
        for (i, a) in atoms.enumerated() {
            // Display-only clip + asymmetric-unit filter.
            if isAtomCulled(i) { continue }
            guard neigh[i].count >= 3 else { continue }
            guard let tris = Geometry.polyhedronFaces(center: a.coord, neighbors: neigh[i], maxNeighbors: 12) else { continue }
            let col = atomColor(at: i, selected: selected.contains(i))
            var j = 0
            while j < tris.count {
                let p0 = tris[j], p1 = tris[j + 1], p2 = tris[j + 2]
                let n = normalize(cross(p1 - p0, p2 - p0))
                for p in [p0, p1, p2] {
                    verts.append(V(x: p.x, y: p.y, z: p.z, nx: n.x, ny: n.y, nz: n.z, r: col.x, g: col.y, b: col.z))
                }
                j += 3
            }
        }
        // negative-cache empty geometry so camera-only frames skip the rebuild.
        if verts.isEmpty {
            cachedPolyKey = key
            cachedPolyBuffer = nil
            cachedPolyVertexCount = 0
            return true
        }
        guard let buf = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<V>.stride, options: []) else {
            // Don't commit the key on allocation failure, or the hit branch would
            // persistently skip the now-nil buffer and never retry.
            return false
        }
        cachedPolyKey = key
        cachedPolyBuffer = buf
        cachedPolyVertexCount = verts.count
        enc.setRenderPipelineState(polyPipeline)
        enc.setVertexBuffer(buf, offset: 0, index: 0)
        enc.setVertexBuffer(frameBuffer, offset: 0, index: 2)
        enc.setFragmentBuffer(frameBuffer, offset: 0, index: 2)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: verts.count)
        return true
    }

    /// Transparent polyhedral rendering: builds ALL triangles from ALL cells,
    /// sorts them back-to-front by centroid depth, and draws with depth writes
    /// disabled so alpha blending composites correctly. Triangle-level sorting
    /// is deterministic and defensible for convex cells. All sorted triangles
    /// are packed into a single contiguous vertex buffer with one draw call.
    func drawPolyhedralTransparent(enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        guard let transparentDepthState = transparentDepthState else { return false }
        enc.setDepthStencilState(transparentDepthState)
        defer { enc.setDepthStencilState(depthStencilState) }

        let atoms = scene.atoms
        guard atoms.count > 1 else { return true }
        let neigh = buildNeighborCoords()
        let selected = Set(scene.selectedAtoms)
        let key = (atoms: atoms, bonds: scene.bonds, selected: scene.selectedAtoms,
                   coordinationNumbers: coordinationNumbers,
                   showCoordinationColors: showCoordinationColors,
                   atomColorScheme: scene.atomColorScheme,
                   atomScale: scene.atomScale,
                   elementOverridesFP: elementOverridesFingerprint())
        // Rebuild the static triangle geometry only when the structural key changes.
        // Per frame we only apply the structure cull and re-sort by view depth.
        if !transparentPolyKeyMatches(key) {
            var atomTris: [[TransparentTri]] = []
            atomTris.reserveCapacity(atoms.count)
            for (i, a) in atoms.enumerated() {
                guard neigh[i].count >= 3 else { atomTris.append([]); continue }
                guard let tris = Geometry.polyhedronFaces(center: a.coord, neighbors: neigh[i], maxNeighbors: 12) else {
                    atomTris.append([]); continue
                }
                let col = atomColor(at: i, selected: selected.contains(i))
                var out: [TransparentTri] = []
                out.reserveCapacity(tris.count / 3)
                var j = 0
                while j < tris.count {
                    let p0 = tris[j], p1 = tris[j + 1], p2 = tris[j + 2]
                    let n = normalize(cross(p1 - p0, p2 - p0))
                    let centroid = (p0 + p1 + p2) / 3.0
                    out.append(TransparentTri(
                        v0: PolyVert(x: p0.x, y: p0.y, z: p0.z, nx: n.x, ny: n.y, nz: n.z, r: col.x, g: col.y, b: col.z),
                        v1: PolyVert(x: p1.x, y: p1.y, z: p1.z, nx: n.x, ny: n.y, nz: n.z, r: col.x, g: col.y, b: col.z),
                        v2: PolyVert(x: p2.x, y: p2.y, z: p2.z, nx: n.x, ny: n.y, nz: n.z, r: col.x, g: col.y, b: col.z),
                        centroid: centroid))
                    j += 3
                }
                atomTris.append(out)
            }
            cachedTransparentPoly = TransparentPolyCache(
                atoms: key.atoms, bonds: key.bonds, selected: key.selected,
                coordinationNumbers: key.coordinationNumbers,
                showCoordinationColors: key.showCoordinationColors,
                atomColorScheme: key.atomColorScheme,
                atomScale: key.atomScale,
                elementOverridesFP: key.elementOverridesFP, atomTris: atomTris)
        }
        guard let cache = cachedTransparentPoly else { return true }

        let view = sceneView(frameBuffer)
        // Per-frame: collect the visible (non-culled) triangles with their view-space
        // centroid depths for back-to-front sorting. Geometry is cached; only this
        // depth sort + repack is recomputed each frame.
        var triData: [(depth: Float, tri: TransparentTri)] = []
        for (i, tris) in cache.atomTris.enumerated() {
            if isAtomCulled(i) { continue }
            for tri in tris {
                let viewPos = view * SIMD4<Float>(tri.centroid, 1.0)
                triData.append((depth: -viewPos.z, tri: tri))
            }
        }
        if triData.isEmpty { return true }
        // Sort back-to-front (largest depth first).
        triData.sort { $0.depth > $1.depth }
        // Pack all sorted triangles into one contiguous vertex buffer.
        var allVerts: [PolyVert] = []
        allVerts.reserveCapacity(triData.count * 3)
        for tri in triData {
            allVerts.append(tri.tri.v0)
            allVerts.append(tri.tri.v1)
            allVerts.append(tri.tri.v2)
        }
        guard let buf = device.makeBuffer(bytes: allVerts,
                                          length: allVerts.count * MemoryLayout<PolyVert>.stride,
                                          options: []) else { return false }
        enc.setRenderPipelineState(polyPipeline)
        enc.setVertexBuffer(buf, offset: 0, index: 0)
        enc.setVertexBuffer(frameBuffer, offset: 0, index: 2)
        enc.setFragmentBuffer(frameBuffer, offset: 0, index: 2)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: allVerts.count)
        return true
    }

    /// Structural-key equality for the transparent polyhedral cache, mirroring the
    /// opaque `drawPolyhedral` cache's comparison (Bond equality includes the
    /// selected lattice image offset).
    func transparentPolyKeyMatches(_ key: (atoms: [Atom], bonds: [Bond], selected: [Int],
                                            coordinationNumbers: [Int], showCoordinationColors: Bool,
                                            atomColorScheme: AtomColorScheme, atomScale: Float,
                                            elementOverridesFP: UInt64)) -> Bool {
        guard let pk = cachedTransparentPoly else { return false }
        return pk.selected == key.selected
            && pk.coordinationNumbers == key.coordinationNumbers
            && pk.showCoordinationColors == key.showCoordinationColors
            && pk.atomColorScheme == key.atomColorScheme
            && pk.atomScale == key.atomScale
            && pk.elementOverridesFP == key.elementOverridesFP
            && pk.atoms.count == key.atoms.count && zip(pk.atoms, key.atoms).allSatisfy { $0.coord == $1.coord && $0.atomicNumber == $1.atomicNumber }
            && pk.bonds == key.bonds
    }
}
