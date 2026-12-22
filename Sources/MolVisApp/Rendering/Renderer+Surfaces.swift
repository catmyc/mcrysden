import AppKit
import Metal
import MetalKit
import simd

/// Isosurfaces, Fermi surface and molecular surface.
extension Renderer {
    // Isosurface cache. Marching cubes over a large grid is comparable in cost to
    // the BZ build (cubic in the sample counts); the result depends only on the
    // scalar field + the iso level, so build once and replay the vertex buffer.
    //
    // The key deliberately does NOT carry the values array (storing [Float] in the
    // per-frame key and comparing element-wise would be O(n) every frame). Instead it
    // carries a renderer-owned `generation` token: a counter bumped only when the
    // field's content, geometry, or iso level actually change (see
    // `scalarFieldGeneration`). The per-frame key comparison — including that token
    // — is therefore O(1) and retains no array.
    struct IsoCacheKey: Equatable {
        var nx: Int, ny: Int, nz: Int
        var origin: SIMD3<Float>, vec0: SIMD3<Float>, vec1: SIMD3<Float>, vec2: SIMD3<Float>
        var isoLevel: Float
        var sign: Float
        var generation: UInt64
        // Clip-plane params (zero/nil-equivalent when no clip is active so the
        // legacy no-clip path keeps byte-identical cache keys and output).
        var clipEnabled: Bool
        var clipH: Int
        var clipK: Int
        var clipL: Int
        var clipDistance: Float
        // Per-shell color so two specs sharing level+sign but differing in color
        // get distinct cache entries (otherwise the second reuses the first's mesh
        // and renders in the wrong color). Packed into a single UInt32
        // (RGBX); the legacy pair's fixed colors are baked in, so its keys stay
        // byte-identical.
        var colorBits: UInt32
    }

    /// Test-only seam: build an IsoCacheKey for a hypothetical shell so tests can
    /// assert the key's equality contract (in particular, that color is part of it)
    /// without rendering. Mirrors the exact key construction in drawIsosurface.
    func testIsoKey(field: ScalarField, isoLevel: Float, sign: Float, color: SIMD3<Float>,
                    clip: SlicePlane?) -> IsoCacheKey {
        let clipEnabled = clip != nil
        return IsoCacheKey(
            nx: field.nx, ny: field.ny, nz: field.nz,
            origin: field.origin, vec0: field.vec[0], vec1: field.vec[1], vec2: field.vec[2],
            isoLevel: isoLevel, sign: sign, generation: 1,
            clipEnabled: clipEnabled,
            clipH: 0, clipK: 0, clipL: 0, clipDistance: 0,
            colorBits: (UInt32((color.x * 255).rounded()) << 16)
                      | (UInt32((color.y * 255).rounded()) << 8)
                      | UInt32((color.z * 255).rounded()))
    }

    /// Draw the molecular (solvent-accessible) surface as a translucent,
    /// depth-tested triangle mesh tinted with `molecularSurfaceSettings.colorHex`
    /// at the configured opacity. Uses the poly (flat-shaded, lit) pipeline with
    /// transparent blending. Skipped when the surface generator returns nil.
    @discardableResult
    func drawMolecularSurface(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        let settings = scene.molecularSurfaceSettings
        guard settings.enabled else {
            // Release the cached GPU buffers when the surface is toggled off so
            // they don't linger until the next (optional) rebuild.
            if cachedMolSurface != nil { cachedMolSurface = nil }
            return true
        }
        let fp = atomFingerprint()
        let overridesFP = elementOverridesFingerprint()
        let color = ColorUtil.hexColor(settings.colorHex) ?? SIMD3<Float>(0.69, 0.74, 0.77)
        if cachedMolSurface == nil ||
            cachedMolSurface!.atomFP != fp ||
            cachedMolSurface!.elementOverridesFP != overridesFP ||
            cachedMolSurface!.probeRadius != settings.probeRadius ||
            cachedMolSurface!.color != color ||
            cachedMolSurface!.opacity != settings.opacity {
            // Pass overrides through so the builder uses overridden vdW radii
            // (falls back to CPK radii when the dictionary is empty).
            guard let mesh = MolecularSurface.mesh(atoms: scene.atoms,
                                                    probeRadius: settings.probeRadius,
                                                    overrides: scene.elementOverrides) else {
                cachedMolSurface = nil
                return true
            }
            // Mesh vertices carry only position + normal; expand indices into a
            // flat lit-vertex stream with per-vertex surface color.
            let vertStride = MemoryLayout<Float>.stride * 9
            guard let vb = device.makeBuffer(length: mesh.positions.count * vertStride, options: []),
                  let ib = device.makeBuffer(bytes: mesh.indices,
                                            length: mesh.indices.count * MemoryLayout<UInt16>.stride,
                                            options: []) else {
                cachedMolSurface = nil
                return true
            }
            let p = vb.contents().assumingMemoryBound(to: Float.self)
            for i in 0..<mesh.positions.count {
                let pos = mesh.positions[i], nrm = mesh.normals[i]
                let o = i * 9
                p[o+0]=pos.x; p[o+1]=pos.y; p[o+2]=pos.z
                p[o+3]=nrm.x; p[o+4]=nrm.y; p[o+5]=nrm.z
                p[o+6]=color.x; p[o+7]=color.y; p[o+8]=color.z
            }
            cachedMolSurface = MolSurfaceCache(atomFP: fp, elementOverridesFP: overridesFP,
                                               probeRadius: settings.probeRadius,
                                               color: color, opacity: settings.opacity,
                                               vertexBuffer: vb, indexBuffer: ib,
                                               indexCount: mesh.indices.count)
        }
        guard let cache = cachedMolSurface, let frameBuffer else { return true }
        // Override the shared frame's opacity for this translucent draw.
        let ptr = frameBuffer.contents().assumingMemoryBound(to: FrameData.self)
        let base = ptr.pointee
        var tframe = base
        tframe.opacity = settings.opacity
        guard let tbuf = device.makeBuffer(bytes: &tframe, length: MemoryLayout<FrameData>.stride, options: []) else { return false }
        enc.setDepthStencilState(transparentDepthState)
        enc.setRenderPipelineState(polyPipeline)
        enc.setVertexBuffer(cache.vertexBuffer, offset: 0, index: 0)
        enc.setVertexBuffer(tbuf, offset: 0, index: 2)
        enc.setFragmentBuffer(tbuf, offset: 0, index: 2)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: cache.indexCount,
                                  indexType: .uint16, indexBuffer: cache.indexBuffer,
                                  indexBufferOffset: 0)
        enc.setDepthStencilState(depthStencilState)
        return true
    }

    // MARK: - Isosurface

    /// Draw the isosurface (marching-cubes mesh over the scene's scalar field) as
    /// a depth-tested triangle surface. Two complementary shells are drawn at
    /// +iso and -iso, tinted differently so positive and negative orbital lobes
    /// remain distinguishable. Cached per (field signature + iso level + sign).
    @discardableResult
    func drawIsosurface(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        guard let field = scene.scalarField, scene.showIsoSurface else { return true }
        // A degenerate geometry (fewer than 3 span vectors) would trap on the
        // `field.vec[0..2]` indexing below when building the IsoCacheKey. Skip the
        // isosurface rather than trap; the Fermi path is protected the same way
        // through IsoMesh's own vec-count guard, so a malformed band never reaches
        // here with a short vec either.
        guard field.vec.count >= 3 else { return true }
        let shells = currentIsoShells()
        let clip = isoClipPlane()
        // When the spec list or clip plane changed since the last rebuild, drop the
        // dynamic caches so every shell rebuilds against the new inputs.
        let specsChanged = cachedIsoSpecSignature != scene.isoSurfaces
        let clipChanged = cachedIsoClip != scene.clipPlane
        if specsChanged || clipChanged {
            cachedIsoBuffers = []
            cachedIsoKeys = []
            cachedIsoTriangleCounts = []
            cachedIsoSpecSignature = scene.isoSurfaces
            cachedIsoClip = scene.clipPlane
        }
        // Keep the dynamic caches sized to the shell count.
        if cachedIsoBuffers.count != shells.count {
            cachedIsoBuffers = [MTLBuffer?](repeating: nil, count: shells.count)
            cachedIsoKeys = [IsoCacheKey?](repeating: nil, count: shells.count)
            cachedIsoTriangleCounts = [Int](repeating: 0, count: shells.count)
        }
        let clipEnabled = clip != nil
        let clipH = scene.clipPlane?.h ?? 0
        let clipK = scene.clipPlane?.k ?? 0
        let clipL = scene.clipPlane?.l ?? 0
        let clipDist = scene.clipPlane?.distance ?? 0
        for (idx, shell) in shells.enumerated() {
            // Legacy shells use scene.isoLevel; spec shells use each spec's own
            // level. The IsoMesh is surfaced at sign*level exactly like the shells.
            let level: Float
            if scene.isoSurfaces.isEmpty {
                level = scene.isoLevel
            } else {
                // `idx` indexes the FILTERED enabled-specs list; map back to the
                // original isoSurfaces to read the spec's level.
                let enabledSpecs = scene.isoSurfaces.filter { $0.enabled }
                level = enabledSpecs[idx].level
            }
            let key = IsoCacheKey(nx: field.nx, ny: field.ny, nz: field.nz,
                                  origin: field.origin,
                                  vec0: field.vec[0], vec1: field.vec[1], vec2: field.vec[2],
                                  isoLevel: shell.sign * level, sign: shell.sign,
                                  generation: scalarFieldGeneration,
                                  clipEnabled: clipEnabled, clipH: clipH, clipK: clipK,
                                  clipL: clipL, clipDistance: clipDist,
                                  colorBits: (UInt32((shell.color.x * 255).rounded()) << 16)
                                            | (UInt32((shell.color.y * 255).rounded()) << 8)
                                            | UInt32((shell.color.z * 255).rounded()))
            if cachedIsoKeys[idx] != key {
                isoRebuildCount += 1
                let mesh = IsoMesh(field: field, isoLevel: shell.sign * level, sign: shell.sign, color: shell.color)
                // A truncated shell (triangle cap hit or Int-overflowed grid) is a
                // partial surface — never cache or render it as a complete one. Surface
                // the failure so the frame drops rather than silently drawing a
                // truncated shell. A valid empty surface (no crossing) has overflow==false
                // and falls through to the triangleCount==0 branch below.
                if mesh.overflow {
                    return false
                }
                // Apply the clipping plane to the shell mesh when active.
                let clipped: FieldSlice.ClippedMesh
                if let clip {
                    clipped = FieldSlice.clipTrianglesWithOverflow(mesh.vertices, plane: clip, keepSide: 1)
                } else {
                    clipped = FieldSlice.ClippedMesh(vertices: mesh.vertices, overflow: false)
                }
                // A clipped shell that overflowed the 5M-triangle cap is a truncated surface
                // — never cache or render it as complete. Surface the failure so the frame
                // drops rather than silently drawing a truncated shell, mirroring the
                // IsoMesh.overflow check above.
                if clipped.overflow {
                    return false
                }
                let verts = clipped.vertices
                if !verts.isEmpty {
                    // A non-empty mesh that fails to allocate is a real failure — do not
                    // cache nil as "empty", or the frame would silently drop the surface
                    // and never retry. Surface the failure instead.
                    guard let buf = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<Float>.stride, options: []) else {
                        return false
                    }
                    cachedIsoBuffers[idx] = buf
                    cachedIsoTriangleCounts[idx] = verts.count / 27
                } else {
                    cachedIsoBuffers[idx] = nil
                    cachedIsoTriangleCounts[idx] = 0
                }
                cachedIsoKeys[idx] = key
            }
            guard let buf = cachedIsoBuffers[idx], cachedIsoTriangleCounts[idx] > 0 else { continue }
            enc.setRenderPipelineState(polyPipeline)
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBuffer(frameBuffer, offset: 0, index: 2)   // FrameData (lighting)
            enc.setFragmentBuffer(frameBuffer, offset: 0, index: 2)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: cachedIsoTriangleCounts[idx] * 3)
        }
        return true
    }

    /// A small per-band color palette so the overlapping bands read distinctly.
    static let fermiPalette: [SIMD3<Float>] = [
        SIMD3<Float>(0.95, 0.30, 0.30),  // red
        SIMD3<Float>(0.30, 0.85, 0.40),  // green
        SIMD3<Float>(0.35, 0.55, 0.95),  // blue
        SIMD3<Float>(0.95, 0.75, 0.20),  // amber
        SIMD3<Float>(0.75, 0.35, 0.95),  // violet
        SIMD3<Float>(0.30, 0.85, 0.85),  // teal
    ]

    /// Draw each band of a Fermi surface as an independent isosurface at the
    /// Fermi energy, tinted per band. Depth-tested so the bands interleave
    /// correctly as the user orbits.
    @discardableResult
    func drawFermiSurface(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        guard let fs = scene.fermiSurface, scene.showFermiSurface else { return true }
        let clip = isoClipPlane()
        // Rebuild when the band COUNT changes OR the clip plane changes. Because
        // cachedFermiBuffers keeps one slot per band (nil for a no-crossing band),
        // the slot count always equals fs.bands.count after the first build — a
        // noncrossing band therefore never triggers a rebuild by count alone.
        if cachedFermiBuffers.count != fs.bands.count || cachedFermiClip != scene.clipPlane {
            var bufs: [MTLBuffer?] = []
            var ok = true
            for (idx, band) in fs.bands.enumerated() {
                let color = Renderer.fermiPalette[idx % Renderer.fermiPalette.count]
                let mesh = IsoMesh(field: band, isoLevel: fs.fermiEnergy, sign: 1, color: color)
                // A truncated band shell is a partial surface — never commit a partial
                // buffer array (its length would match fs.bands.count and defeat the
                // rebuild guard, silently dropping that band). Abort and surface it.
                if mesh.overflow {
                    ok = false
                    break
                }
                // Apply the clipping plane to the band mesh when active.
                let clipped: FieldSlice.ClippedMesh
                if let clip {
                    clipped = FieldSlice.clipTrianglesWithOverflow(mesh.vertices, plane: clip, keepSide: 1)
                } else {
                    clipped = FieldSlice.ClippedMesh(vertices: mesh.vertices, overflow: false)
                }
                // A clipped band that overflowed the 5M-triangle cap is a truncated surface
                // — never cache or render it as complete. Surface the failure so the frame
                // drops rather than silently drawing a truncated band, mirroring the
                // IsoMesh.overflow check above.
                if clipped.overflow {
                    ok = false
                    break
                }
                let verts = clipped.vertices
                if !verts.isEmpty {
                    // A non-empty band that fails to allocate must not commit a partial
                    // array (its length would then match fs.bands.count and defeat the
                    // rebuild guard, silently dropping that band). Abort and surface it.
                    if let buf = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<Float>.stride, options: []) {
                        bufs.append(buf)
                    } else {
                        ok = false
                        break
                    }
                } else {
                    bufs.append(nil)   // no-crossing band: keep a nil slot
                }
            }
            guard ok else { return false }
            cachedFermiBuffers = bufs
            cachedFermiClip = scene.clipPlane
            fermiRebuildCount += 1
        }
        enc.setRenderPipelineState(polyPipeline)
        for case let buf? in cachedFermiBuffers {
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            enc.setVertexBuffer(frameBuffer, offset: 0, index: 2)
            enc.setFragmentBuffer(frameBuffer, offset: 0, index: 2)
            let vertexCount = buf.length / (9 * MemoryLayout<Float>.stride)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount)
        }
        return true
    }

    // MARK: - Iso spec / clip-plane helpers

    /// Parse a "#RRGGBB" (or "RRGGBB") hex string into a linear 0…1 SIMD3<Float>.
    /// Falls back to the classic cool-blue default on malformed input.
    static func colorFromHex(_ hex: String) -> SIMD3<Float> {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else {
            return SIMD3<Float>(0.30, 0.62, 0.95)
        }
        return SIMD3<Float>(Float((v >> 16) & 0xFF) / 255.0,
                           Float((v >> 8) & 0xFF) / 255.0,
                           Float(v & 0xFF) / 255.0)
    }

    /// The ordered list of shells to render this frame. Legacy (empty specs) → the
    /// classic ±isoLevel blue/orange pair; otherwise one shell per enabled spec.
    func currentIsoShells() -> [(sign: Float, color: SIMD3<Float>)] {
        if scene.isoSurfaces.isEmpty {
            return [(1, SIMD3<Float>(0.30, 0.62, 0.95)),
                    (-1, SIMD3<Float>(0.95, 0.45, 0.25))]
        }
        return scene.isoSurfaces.filter { $0.enabled }.map { ($0.sign, Renderer.colorFromHex($0.colorHex)) }
    }

    /// The world-space clipping plane for isosurfaces this frame, or nil when no
    /// clip is active. Built from scene.clipPlane via the fractional→world helper.
    func isoClipPlane() -> SlicePlane? {
        guard let clip = scene.clipPlane, clip.enabled, clip.applyToIsosurfaces,
              let cell = scene.cell else { return nil }
        return SlicePlane.fromFractional(h: clip.h, k: clip.k, l: clip.l,
                                         distance: clip.distance, cell: cell)
    }

    /// Fractional-space cull parameters for structure atoms, or nil when no
    /// structure clip is active. Returns the (hkl, distance) pair for the test
    /// `dot(frac, hkl) >= distance - 1e-4`.
    func structureClipParams() -> (hkl: SIMD3<Float>, distance: Float)? {
        guard let clip = scene.clipPlane, clip.enabled, clip.applyToStructure,
              let cell = scene.cell else { return nil }
        let hkl = SIMD3<Float>(Float(clip.h), Float(clip.k), Float(clip.l))
        guard simd_length(hkl) > 1e-9 else { return nil }
        // Confirm the cell is non-singular (same guard as the slab convention).
        let det = simd_dot(cell.a, simd_cross(cell.b, cell.c))
        guard abs(det) >= 1e-6 else { return nil }
        return (hkl, clip.distance)
    }
}
