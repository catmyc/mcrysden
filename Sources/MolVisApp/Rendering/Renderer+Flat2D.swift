import AppKit
import Metal
import MetalKit
import simd

/// Flat screen-space primitives for the 2D display modes.
extension Renderer {
    // MARK: - True 2D primitives (flat screen-space atoms + 1px bonds)

    /// Project a world point to normalized device coordinates using the given
    /// view/proj. Returns NDC xy (the flat 2D shader places its quads directly
    /// in NDC, ignoring depth).
    func projectNDC(_ world: SIMD3<Float>, view: float4x4, proj: float4x4) -> SIMD2<Float> {
        let clip = proj * view * SIMD4<Float>(world, 1)
        guard clip.w > 1e-6 else { return SIMD2<Float>(0, 0) }
        return SIMD2<Float>(clip.x / clip.w, clip.y / clip.w)
    }

    /// Read the view matrix out of a FrameData buffer (for projection helpers).
    func sceneView(_ fb: MTLBuffer?) -> float4x4 {
        (fb?.contents().assumingMemoryBound(to: FrameData.self).pointee.view) ?? matrix_identity_float4x4
    }

    /// Read the projection matrix out of a FrameData buffer.
    func sceneProj(_ fb: MTLBuffer?) -> float4x4 {
        (fb?.contents().assumingMemoryBound(to: FrameData.self).pointee.proj) ?? matrix_identity_float4x4
    }

    /// 2D atoms: a filled disc per atom, drawn as a small screen-space quad that
    /// the flat shader masks to a unit circle. Avoids the tessellated sphere so
    /// these modes are cheap and resolution-independent.
    @discardableResult
    func drawAtoms2D(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?, w: Int, h: Int) -> Bool {
        let view = sceneView(frameBuffer)
        let proj = sceneProj(frameBuffer)
        let atoms = scene.atoms
        guard !atoms.isEmpty else { return true }
        let selected = Set(scene.selectedAtoms)

        struct V { var px: Float; var py: Float; var lx: Float; var ly: Float; var r: Float; var g: Float; var b: Float }
        var verts: [V] = []
        verts.reserveCapacity(atoms.count * 6)
        let wF = Float(w), hF = Float(h)
        for (i, a) in atoms.enumerated() {
            // Display-only clip + asymmetric-unit filter (mirrors drawAtoms).
            if isAtomCulled(i) { continue }
            let ndc = projectNDC(a.coord, view: view, proj: proj)
            let rPx: Float = scene.displayMode == .point2D
                ? 2.5
                : max(3.0, elementCovalentRadius(a.atomicNumber) * scene.atomScale * 12.0)
            let rx = rPx / (wF * 0.5)
            let ry = rPx / (hF * 0.5)
            let c = atomColor(at: i, selected: selected.contains(i))
            let corners: [(Float, Float)] = [(-1, -1), (1, -1), (-1, 1), (-1, 1), (1, -1), (1, 1)]
            for (lx, ly) in corners {
                verts.append(V(px: ndc.x + lx * rx, py: ndc.y + ly * ry, lx: lx, ly: ly, r: c.x, g: c.y, b: c.z))
            }
        }
        if verts.isEmpty { return true }
        guard let buf = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<V>.stride, options: []) else { return false }
        enc.setRenderPipelineState(flat2DPipeline)
        enc.setVertexBuffer(buf, offset: 0, index: 0)
        enc.setFragmentBuffer(frameBuffer, offset: 0, index: 2)  // FrameData (opacity) for flat2D_f
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: verts.count)
        return true
    }

    /// 2D bonds: screen-space line segments drawn as quads through the flat2D
    /// pipeline so they honor opacity (unlike the line pipeline which is opaque).
    /// Each segment is expanded perpendicular to its screen-space direction.
    @discardableResult
    func drawBonds2D(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        guard scene.displayMode == .ballStick2D || scene.displayMode == .line2D else { return true }
        let atoms = scene.atoms
        guard atoms.count > 1 else { return true }
        let view = sceneView(frameBuffer)
        let proj = sceneProj(frameBuffer)
        let wF = Float(lastW), hF = Float(lastH)
        let bondWidth: Float = 2.0  // pixels
        let halfW = bondWidth / (wF * 0.5)
        let halfH = bondWidth / (hF * 0.5)
        let bondColor: SIMD3<Float> = scene.unicolorBonds
            ? (ColorUtil.hexColor(scene.unicolorBondHex) ?? SIMD3<Float>(0.5, 0.5, 0.5))
            : SIMD3<Float>(0.35, 0.35, 0.35)

        struct V { var px: Float; var py: Float; var lx: Float; var ly: Float; var r: Float; var g: Float; var b: Float }
        var verts: [V] = []
        verts.reserveCapacity(scene.bonds.count * 6)
        for b in scene.bonds {
            guard b.i >= 0, b.i < atoms.count, b.j >= 0, b.j < atoms.count else { continue }
            // Display-only clip: cull bonds where BOTH endpoints are culled.
            if b.i < frameStructureCull.count && b.j < frameStructureCull.count,
               frameStructureCull[b.i] && frameStructureCull[b.j] { continue }
            // Asymmetric-unit filter: drop bonds touching a dropped atom.
            if b.i < frameRepetitionCull.count && frameRepetitionCull[b.i] ||
               b.j < frameRepetitionCull.count && frameRepetitionCull[b.j] { continue }
            guard let disp = displayedBondDisplacement(b) else { continue }
            let a = atoms[b.i].coord
            guard let ndc0 = projectNDC2D(a, view: view, proj: proj),
                  let ndc1 = projectNDC2D(a + disp, view: view, proj: proj) else { continue }
            let dir = SIMD2<Float>(ndc1.x - ndc0.x, ndc1.y - ndc0.y)
            let dirLen = simd_length(dir)
            guard dirLen > 1e-6 else { continue }
            let perp = SIMD2<Float>(-dir.y, dir.x) / dirLen
            let o = SIMD2<Float>(perp.x * halfW, perp.y * halfH)
            let v00 = SIMD2<Float>(ndc0.x + o.x, ndc0.y + o.y)
            let v01 = SIMD2<Float>(ndc0.x - o.x, ndc0.y - o.y)
            let v10 = SIMD2<Float>(ndc1.x + o.x, ndc1.y + o.y)
            let v11 = SIMD2<Float>(ndc1.x - o.x, ndc1.y - o.y)
            // Two triangles: (v00, v01, v10) and (v01, v11, v10)
            for (px, py) in [(v00.x, v00.y), (v01.x, v01.y), (v10.x, v10.y), (v01.x, v01.y), (v11.x, v11.y), (v10.x, v10.y)] {
                verts.append(V(px: px, py: py, lx: 0, ly: 0, r: bondColor.x, g: bondColor.y, b: bondColor.z))
            }
        }
        if verts.isEmpty { return true }
        guard let buf = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<V>.stride, options: []) else { return false }
        enc.setRenderPipelineState(flat2DPipeline)
        enc.setVertexBuffer(buf, offset: 0, index: 0)
        enc.setFragmentBuffer(frameBuffer, offset: 0, index: 2)  // FrameData (opacity) for flat2D_f
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: verts.count)
        return true
    }

    /// Project a world point to NDC for 2D rendering, returning nil if the point
    /// is behind the camera or produces non-finite coordinates.
    func projectNDC2D(_ world: SIMD3<Float>, view: float4x4, proj: float4x4) -> SIMD2<Float>? {
        let clip = proj * view * SIMD4<Float>(world, 1)
        guard clip.w > 1e-6 else { return nil }
        let ndc = SIMD2<Float>(clip.x / clip.w, clip.y / clip.w)
        guard ndc.x.isFinite && ndc.y.isFinite else { return nil }
        return ndc
    }
}
