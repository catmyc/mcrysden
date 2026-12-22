import AppKit
import Metal
import MetalKit
import simd

/// H-bonds, measurements, orientation gizmo and shared line helpers.
extension Renderer {
    /// Draw detected H-bonds (`scene.hbondPairs`) as thin dashed line segments
    /// between each hydrogen and its acceptor, tinted with
    /// `hbondSettings.colorHex`. Reuses the existing line primitive with a
    /// reduced width; deterministic (sorted) output.
    @discardableResult
    func drawHbonds(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        guard scene.hbondSettings.enabled, !scene.hbondPairs.isEmpty else { return true }
        let atoms = scene.atoms
        let pairs = scene.hbondPairs.sorted {
            ($0.donor, $0.hydrogen, $0.acceptor) < ($1.donor, $1.hydrogen, $1.acceptor)
        }
        let color = ColorUtil.hexColor(scene.hbondSettings.colorHex) ?? SIMD3<Float>(0.53, 0.8, 1.0)
        // Dashed look: emit short sub-segments with gaps along each H-bond.
        let dashes = 8
        var verts: [SIMD3<Float>] = []
        verts.reserveCapacity(pairs.count * dashes * 2)
        for p in pairs {
            guard p.donor >= 0, p.donor < atoms.count,
                  p.hydrogen >= 0, p.hydrogen < atoms.count,
                  p.acceptor >= 0, p.acceptor < atoms.count else { continue }
            // Cull a dashed segment if any of its three atoms is culled (structure
            // clip or asymmetric-unit filter), matching the bond/atom draw paths.
            if isAtomCulled(p.donor) || isAtomCulled(p.hydrogen) || isAtomCulled(p.acceptor) { continue }
            let h = atoms[p.hydrogen].coord
            // For crystals the bond reaches the periodic image that satisfied the
            // H…A criteria; for molecules the home copy is used.
            let a = p.acceptorImage ?? atoms[p.acceptor].coord
            for s in 0..<dashes where s % 2 == 0 {
                let t0 = Float(s) / Float(dashes)
                let t1 = Float(s + 1) / Float(dashes)
                verts.append(h + (a - h) * t0)
                verts.append(h + (a - h) * t1)
            }
        }
        guard !verts.isEmpty else { return true }
        return drawLineBuffer(verts, color: color, enc: enc, frameBuffer: frameBuffer)
    }

    /// Draw measurement lines between selected atoms in 3D space.
    @discardableResult
    func drawMeasurements(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        let verts = measurementLineVertices()
        // All pairs invalid: nothing to draw, but still a successful no-op.
        guard !verts.isEmpty else { return true }
        enc.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(lastW), height: Double(lastH),
                                    znear: 0, zfar: 1))
        enc.setDepthStencilState(overlayDepthState)
        return drawLineBuffer(verts, color: SIMD3<Float>(0.2, 0.6, 1), enc: enc, frameBuffer: frameBuffer)
    }

    /// Returns the world-space line vertices used for measurement overlays.
    /// Distance measurements use the same minimum-image displacement as the
    /// measurement readout; all other measurements retain their direct polyline.
    static func measurementLineVertices(for scene: Scene) -> [SIMD3<Float>] {
        guard scene.measurementMode != .none else { return [] }
        let selected = scene.selectedAtoms
        guard selected.count >= 2 else { return [] }
        let atoms = scene.atoms

        if scene.measurementMode == .distance {
            return lockedDistanceLineVertices(for: scene) ?? []
        }

        var verts: [SIMD3<Float>] = []
        verts.reserveCapacity(selected.count * 2)
        for i in 0..<(selected.count - 1) {
            let a = selected[i], b = selected[i + 1]
            // Skip a single bad pair rather than dropping valid segments collected
            // so far; guard stale negative and out-of-range indices as well.
            guard a >= 0, b >= 0, a < atoms.count, b < atoms.count else { continue }
            let from = atoms[a].coord, to = atoms[b].coord
            guard from.isFinite, to.isFinite else { continue }
            verts.append(from)
            verts.append(to)
        }
        return verts
    }

    /// Resolve a distance line only from the locked result that belongs to the
    /// current ordered selection. A missing or stale result is not permission to
    /// run the periodic solver again: the readout and overlay must agree.
    static func lockedDistanceLineVertices(for scene: Scene) -> [SIMD3<Float>]? {
        let selected = scene.selectedAtoms
        guard scene.measurementMode == .distance,
              selected.count == 2,
              let result = scene.measurementResult,
              result.mode == .distance,
              result.atomIndices == selected,
              result.value.isFinite else { return nil }

        let atoms = scene.atoms
        let sourceIndex = selected[0], targetIndex = selected[1]
        guard sourceIndex >= 0, sourceIndex < atoms.count,
              targetIndex >= 0, targetIndex < atoms.count else { return nil }
        let source = atoms[sourceIndex].coord
        let target = atoms[targetIndex].coord
        guard source.isFinite, target.isFinite,
              let displacement = PeriodicGeometry.minimumImageDisplacement(
                  from: source, to: target, cell: scene.cell, periodicDim: scene.periodicDim
              ) else { return nil }
        let endpoint = source + displacement
        guard endpoint.isFinite else { return nil }
        return [source, endpoint]
    }

    /// Camera redraws do not change measurement geometry. Keep just one resolved
    /// distance entry; the key is deliberately limited to the two selected atoms
    /// and measurement inputs rather than the full atom array.
    func measurementLineVertices() -> [SIMD3<Float>] {
        guard scene.measurementMode == .distance else {
            return Renderer.measurementLineVertices(for: scene)
        }
        guard let key = Renderer.distanceLineCacheKey(for: scene) else { return [] }
        if cachedDistanceLineKey == key {
            return cachedDistanceLineVertices ?? []
        }

        distanceLineResolveCount += 1
        let resolved = Renderer.lockedDistanceLineVertices(for: scene)
        cachedDistanceLineKey = key
        cachedDistanceLineVertices = resolved
        return resolved ?? []
    }

    /// Screen-space orientation gizmo: a fixed-size triad of bold arrows pinned
    /// to the bottom-left corner of the viewport, showing how the world x/y/z
    /// axes are currently oriented. It rotates as you orbit but never scales
    /// with zoom.
    ///
    /// Arrows are real lit 3D geometry (cylinder shaft + cone head) drawn
    /// through the SAME pipeline as atoms and bonds, in a miniature scene of
    /// their own: a view matrix built from just the camera rotation (so the
    /// triad spins with your orbit) and a fixed orthographic projection sized
    /// to a corner sub-viewport (so the arrows keep a constant pixel size at
    /// any zoom). This is the standard orientation-gizmo construction.
    @discardableResult
    func drawOrientationGizmo(_ enc: MTLRenderCommandEncoder, camera: Camera, w: Int, h: Int) -> Bool {
        let gSize = max(72.0, Double(min(w, h)) * 0.16)
        let margin = 14.0
        enc.setViewport(MTLViewport(originX: margin, originY: Double(h) - gSize - margin,
                                    width: gSize, height: gSize, znear: 0, zfar: 1))

        let worldToView = float4x4(camera.rotation).transpose
        let half: Float = 1.05
        let proj = float4x4(orthographicLeft: -half, right: half, bottom: -half, top: half,
                            near: -10, far: 10)
        var arrowFrame = Renderer.makeFrame(view: matrix_identity_float4x4, proj: proj,
                                            lighting: scene.lighting,
                                            eye: SIMD3<Float>(0, 0, 100))
        // Apply the multi-light rig to the gizmo arrows exactly as the main scene
        // does. The gizmo uses an identity view, so its light direction stays in
        // camera space — keeping the light camera-relative (AGENTS invariant).
        if let light = multiLightDir(view: matrix_identity_float4x4) {
            arrowFrame.lightDir = light.dir
            arrowFrame.diffuse = min(scene.lighting.diffuse * light.intensity, 1.0)
        }
        guard let arrowFB = device.makeBuffer(bytes: &arrowFrame, length: MemoryLayout<FrameData>.stride, options: []) else { return false }
        var labelFrame = Renderer.makeFrame(view: worldToView, proj: proj,
                                            lighting: scene.lighting,
                                            eye: SIMD3<Float>(0, 0, 100))
        guard let labelFB = device.makeBuffer(bytes: &labelFrame, length: MemoryLayout<FrameData>.stride, options: []) else { return false }
        enc.setRenderPipelineState(atomPipeline)
        enc.setDepthStencilState(overlayDepthState)

        let shaftLen: Float = 0.62, shaftR: Float = 0.05
        let headLen: Float = 0.22, headR: Float = 0.13
        struct Axis { let worldAxis: SIMD3<Float>; let dir: SIMD3<Float>; let color: SIMD3<Float> }
        let axes = [
            Axis(worldAxis: SIMD3<Float>(1, 0, 0), dir: (worldToView * SIMD4<Float>(1, 0, 0, 0)).xyz, color: SIMD3<Float>(1, 0.2, 0.2)),
            Axis(worldAxis: SIMD3<Float>(0, 1, 0), dir: (worldToView * SIMD4<Float>(0, 1, 0, 0)).xyz, color: SIMD3<Float>(0.2, 1, 0.2)),
            Axis(worldAxis: SIMD3<Float>(0, 0, 1), dir: (worldToView * SIMD4<Float>(0, 0, 1, 0)).xyz, color: SIMD3<Float>(0.2, 0.2, 1)),
        ]
        func shaftModel(_ a: Axis) -> float4x4 {
            float4x4(translation: a.dir * shaftLen * 0.5) * Renderer.gizmoArrowRotation(worldToView: worldToView, worldAxis: a.worldAxis) *
            float4x4(scale: SIMD3<Float>(shaftR, shaftLen, shaftR))
        }
        func headModel(_ a: Axis) -> float4x4 {
            float4x4(translation: a.dir * shaftLen) * Renderer.gizmoArrowRotation(worldToView: worldToView, worldAxis: a.worldAxis) *
            float4x4(scale: SIMD3<Float>(headR, headLen, headR))
        }

        func drawInstances(_ meshVB: MTLBuffer, _ meshIB: MTLBuffer,
                           _ model: (Axis) -> float4x4) -> Bool {
            var inst: [InstanceData] = []
            for a in axes {
                inst.append(InstanceData(model: model(a), color: SIMD4(a.color, 1),
                                         radius: 1.0, metalness: 0.0,
                                         aoFactor: 1.0, shadowFactor: 1.0))
            }
            guard let buf = device.makeBuffer(bytes: inst, length: inst.count * MemoryLayout<InstanceData>.stride, options: []) else { return false }
            enc.setVertexBuffer(meshVB, offset: 0, index: 0)
            enc.setVertexBuffer(buf, offset: 0, index: 1)
            enc.setVertexBuffer(arrowFB, offset: 0, index: 2)
            enc.setFragmentBuffer(arrowFB, offset: 0, index: 2)
            enc.drawIndexedPrimitives(type: .triangle,
                                      indexCount: meshIB.length / MemoryLayout<UInt16>.stride,
                                      indexType: .uint16, indexBuffer: meshIB, indexBufferOffset: 0,
                                      instanceCount: inst.count)
            return true
        }
        guard drawInstances(cylinderVB, cylinderIB, shaftModel) else { return false }
        guard drawInstances(coneVB, coneIB, headModel) else { return false }

        let tipLen = shaftLen + headLen
        let lo: Float = tipLen + 0.07
        let hs: Float = 0.04
        typealias V = SIMD3<Float>
        let labelData: [(V, V, [V])] = [
            (V(lo,0,0), V(1,0.2,0.2), [V(-hs,-hs,0),V(hs,hs,0), V(-hs,hs,0),V(hs,-hs,0)]),
            (V(0,lo,0), V(0.2,1,0.2), [V(-hs,hs,0),V(0,0,0), V(hs,hs,0),V(0,0,0), V(0,0,0),V(0,-hs,0)]),
            (V(0,0,lo), V(0.2,0.2,1), [V(-hs,hs,0),V(hs,hs,0), V(hs,hs,0),V(-hs,-hs,0), V(-hs,-hs,0),V(hs,-hs,0)]),
        ]
        enc.setRenderPipelineState(linePipeline)
        for (pos, col, segs) in labelData {
            let verts = segs.map { $0 + pos }
            var c = col
            guard let cb = device.makeBuffer(bytes: &c, length: MemoryLayout<SIMD3<Float>>.stride, options: []) else { return false }
            guard let vb = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<SIMD3<Float>>.stride, options: []) else { return false }
            enc.setVertexBuffer(vb, offset: 0, index: 0)
            enc.setVertexBuffer(cb, offset: 0, index: 3)
            enc.setVertexBuffer(labelFB, offset: 0, index: 2)
            enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: segs.count)
        }
        return true
    }

    @discardableResult
    /// Endpoints of a 3-axis cross (three orthogonal line segments of half-length
    /// `half`) centered at `world`. The segments lie along the world x/y/z axes so
    /// the cross reads correctly from any viewpoint. Returns [] for a non-finite
    /// center so callers never hand the line pipeline a garbage position.
    static func crossLineSegments(_ world: SIMD3<Float>, half: Float) -> [SIMD3<Float>] {
        guard world.x.isFinite && world.y.isFinite && world.z.isFinite else { return [] }
        guard half.isFinite, half > 0 else { return [] }
        let ax = SIMD3<Float>(half, 0, 0), ay = SIMD3<Float>(0, half, 0), az = SIMD3<Float>(0, 0, half)
        return [world - ax, world + ax, world - ay, world + ay, world - az, world + az]
    }

    /// Generate line segments for a star-shaped marker: a 3-axis cross plus
    /// diagonal "sparkle" lines in every octant. More visually prominent than
    /// a plain cross, so high-symmetry k-path nodes read clearly against the
    /// BZ faces and structure. The sparkle lines use a shorter half-length so
    /// the central cross still dominates. Returns [] for a non-finite center.
    static func starMarkerSegments(_ world: SIMD3<Float>, half: Float) -> [SIMD3<Float>] {
        guard world.x.isFinite && world.y.isFinite && world.z.isFinite else { return [] }
        guard half.isFinite, half > 0 else { return [] }
        // Primary cross axes.
        let ax = SIMD3<Float>(half, 0, 0), ay = SIMD3<Float>(0, half, 0), az = SIMD3<Float>(0, 0, half)
        var segs = [world - ax, world + ax, world - ay, world + ay, world - az, world + az]
        // Diagonal sparkle lines (shortened to 45% of the primary half-length)
        // in the XY, XZ, and YZ planes — 3 extra line segments total.
        let s = half * 0.45
        let dxy = SIMD3<Float>(s, s, 0), dxz = SIMD3<Float>(s, 0, s), dyz = SIMD3<Float>(0, s, s)
        segs.append(contentsOf: [
            world - dxy, world + dxy,   // XY-plane diagonals
            world - dxz, world + dxz,   // XZ-plane diagonals
            world - dyz, world + dyz,   // YZ-plane diagonals
        ])
        return segs
    }

    /// Expand world-space line segments into NDC-space quads for configurable
    /// line width. Each segment (p0,p1) becomes 4 vertices (2 triangles) expanded
    /// perpendicular to the line direction in NDC by half the pixel width.
    func expandLineSegmentsToQuads(_ verts: [SIMD3<Float>], view: float4x4, proj: float4x4,
                                            viewportW: Int, viewportH: Int,
                                            pixelWidth: Float) -> [SIMD3<Float>]? {
        guard verts.count >= 2, verts.count % 2 == 0 else { return nil }
        let wF = Float(viewportW)
        let hF = Float(viewportH)
        guard wF > 0, hF > 0 else { return nil }
        var result: [SIMD3<Float>] = []
        result.reserveCapacity(verts.count * 3)
        var i = 0
        while i < verts.count {
            let p0 = verts[i], p1 = verts[i + 1]
            let view0 = view * SIMD4<Float>(p0, 1)
            let view1 = view * SIMD4<Float>(p1, 1)
            let clip0 = proj * view0
            let clip1 = proj * view1
            guard clip0.w > 1e-6, clip1.w > 1e-6 else { i += 2; continue }
            let ndc0 = clip0.xyz / clip0.w
            let ndc1 = clip1.xyz / clip1.w
            // Compute perpendicular in pixel space, then convert back to NDC.
            // This gives correct aspect ratio: x NDC units = wF/2 pixels,
            // y NDC units = hF/2 pixels.
            let dxNDCPerPixel = 2.0 / wF
            let dyNDCPerPixel = 2.0 / hF
            let dirPixels = SIMD2<Float>((ndc1.x - ndc0.x) / dxNDCPerPixel,
                                        (ndc1.y - ndc0.y) / dyNDCPerPixel)
            let dirLenPixels = simd_length(dirPixels)
            guard dirLenPixels > 1e-6 else { i += 2; continue }
            let perpPixels = SIMD2<Float>(-dirPixels.y, dirPixels.x) / dirLenPixels
            // Half-width in NDC units (per-axis scaling for correct aspect).
            let ox = perpPixels.x * (pixelWidth * 0.5) * dxNDCPerPixel
            let oy = perpPixels.y * (pixelWidth * 0.5) * dyNDCPerPixel
            // Preserve each endpoint's NDC z (not an average).
            let v00 = SIMD3<Float>(ndc0.x + ox, ndc0.y + oy, ndc0.z)
            let v01 = SIMD3<Float>(ndc0.x - ox, ndc0.y - oy, ndc0.z)
            let v10 = SIMD3<Float>(ndc1.x + ox, ndc1.y + oy, ndc1.z)
            let v11 = SIMD3<Float>(ndc1.x - ox, ndc1.y - oy, ndc1.z)
            result.append(contentsOf: [v00, v01, v10, v01, v11, v10])
            i += 2
        }
        return result.isEmpty ? nil : result
    }

    /// Compute the model rotation for a gizmo arrow. The gizmo renders in
    /// camera space (view = identity), with arrows pointing along the
    /// camera-space direction of a world axis.
    ///
    /// A naive `rotation(fromYTo: dir)` rotates the cylinder's +Y to `dir`, but
    /// the resulting surface normals `rot(Y->dir) * n_local` do NOT match the
    /// main scene's normals `worldToView * rot(Y->worldAxis) * n_local` in
    /// general -- rotation composition does not commute with `worldToView`.
    /// The mismatch makes the gizmo's diffuse shading disagree with the
    /// structure's: the dark side appears to rotate with the arrow instead of
    /// staying viewer-fixed.
    ///
    /// Pre-composing with `worldToView` fixes this while the arrow still points
    /// along `dir = worldToView * worldAxis`: the normals become
    /// `worldToView * rot(Y->worldAxis) * n_local`, whose dot product with the
    /// camera-space light `viewLight` equals the main scene's
    /// `dot(rot(Y->worldAxis)*n_local, worldToView^T * viewLight)`. The gizmo
    /// then shares the main scene's lighting basis.
    ///
    /// `worldAxis` is passed directly rather than recovered by inverting
    /// `worldToView * worldAxis = dir`; it is already known (a coordinate
    /// axis), so no inversion/reconstruction is needed.
    static func gizmoArrowRotation(worldToView: float4x4, worldAxis: SIMD3<Float>) -> float4x4 {
        return worldToView * .rotation(fromYTo: worldAxis)
    }

    /// Draw a line buffer with an optional explicit line width. When `lineWidth`
    /// is nil, the scene's global `lineWidth` is used. Callers that need a
    /// specific width (e.g. the BZ k-path) pass an explicit value.
    func drawLineBuffer(_ verts: [SIMD3<Float>], color: SIMD3<Float>,
                                enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?,
                                lineWidth: Float? = nil) -> Bool {
        let width = lineWidth ?? scene.lineWidth
        if width <= 1.0 {
            guard let lineVB = device.makeBuffer(bytes: verts,
                                                 length: verts.count * MemoryLayout<SIMD3<Float>>.stride,
                                                 options: []) else { return false }
            var c = color
            guard let colorBuf = device.makeBuffer(bytes: &c, length: MemoryLayout<SIMD3<Float>>.stride, options: []) else { return false }
            enc.setRenderPipelineState(linePipeline)
            enc.setVertexBuffer(lineVB, offset: 0, index: 0)
            enc.setVertexBuffer(colorBuf, offset: 0, index: 3)
            enc.setVertexBuffer(frameBuffer, offset: 0, index: 2)
            enc.setFragmentBuffer(frameBuffer, offset: 0, index: 2)  // FrameData (opacity) for lf_main
            enc.drawPrimitives(type: .line, vertexStart: 0, vertexCount: verts.count)
        } else {
            let view = sceneView(frameBuffer)
            let proj = sceneProj(frameBuffer)
            guard let quads = expandLineSegmentsToQuads(verts, view: view, proj: proj,
                                                         viewportW: lastW, viewportH: lastH,
                                                         pixelWidth: width) else { return true }
            guard let lineVB = device.makeBuffer(bytes: quads,
                                                 length: quads.count * MemoryLayout<SIMD3<Float>>.stride,
                                                 options: []) else { return false }
            var c = color
            guard let colorBuf = device.makeBuffer(bytes: &c, length: MemoryLayout<SIMD3<Float>>.stride, options: []) else { return false }
            enc.setRenderPipelineState(thickLinePipeline)
            enc.setVertexBuffer(lineVB, offset: 0, index: 0)
            enc.setVertexBuffer(colorBuf, offset: 0, index: 3)
            enc.setFragmentBuffer(frameBuffer, offset: 0, index: 2)  // FrameData (opacity) for thickLine_f
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: quads.count)
        }
        return true
    }
}
