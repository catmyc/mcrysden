import AppKit
import Metal
import MetalKit
import simd

/// Volume slices and the in-scene colour plane.
extension Renderer {
    /// Key for a cached volume slice texture.
    struct SliceTextureKey: Equatable {
        var h: Int, k: Int, l: Int
        var distance: Float
        var generation: UInt64
        var colormapRaw: String
    }

    struct ColorPlaneTextureKey: Equatable {
        var cols: Int, rows: Int
        var origin: SIMD3<Float>
        var vec0: SIMD3<Float>, vec1: SIMD3<Float>
        var valueBase: UnsafeRawPointer?   // base of RETAINED flat, never a scoped temporary
        var colormapRaw: String
    }

    // MARK: - Volume slice texture generation

    /// Pure helper: convert a sampled slice's values + mask + colormap into RGBA8
    /// bytes. Alpha 0 where the mask is false (masked sample); alpha 255 where
    /// valid (mask true or mask==nil meaning all valid). Exposed for tests.
    static func sliceTextureBytes(values: [Float], mask: [Bool]?, minValue: Float,
                                  maxValue: Float, colormap: Colormap) -> [UInt8] {
        let count = values.count
        var bytes = [UInt8](repeating: 0, count: count * 4)
        let range = maxValue - minValue
        guard range > 1e-9 else {
            // Constant field: every sample maps to the same color.
            let (r, g, b) = colormap.rgb8(minValue)
            for i in 0..<count {
                let valid = mask?[i] ?? true
                let o = i * 4
                bytes[o] = r; bytes[o+1] = g; bytes[o+2] = b
                bytes[o+3] = valid ? 255 : 0
            }
            return bytes
        }
        for i in 0..<count {
            let t = (values[i] - minValue) / range
            let (r, g, b) = colormap.rgb8(t)
            let valid = mask?[i] ?? true
            let o = i * 4
            bytes[o] = r; bytes[o+1] = g; bytes[o+2] = b
            bytes[o+3] = valid ? 255 : 0
        }
        return bytes
    }

    /// Build (or reuse) the RGBA8 texture for one volume slice. Returns nil for a
    /// malformed plane (fromFractional/sample nil) or an allocation failure. The
    /// texture is cached per (field generation, slice params, colormap).
    func textureForVolumeSlice(_ slice: VolumeSlice, field: ScalarField,
                                       colormap: Colormap) -> MTLTexture? {
        let key = SliceTextureKey(h: slice.h, k: slice.k, l: slice.l,
                                  distance: slice.distance,
                                  generation: sliceFieldGeneration,
                                  colormapRaw: colormap.rawValue)
        // Find the matching cached slot by key identity (the slice list order is
        // stable, but a slice may be toggled/disabled, so we rebuild per-frame).
        for (idx, cached) in cachedSliceKeys.enumerated() {
            if cached == key, let tex = cachedSliceTextures[idx] { return tex }
        }
        // Rebuild: sample the field on the fractional plane.
        guard let cell = scene.cell else { return nil }
        guard let plane = SlicePlane.fromFractional(h: slice.h, k: slice.k, l: slice.l,
                                                     distance: slice.distance, cell: cell) else {
            return nil
        }
        guard let sampled = FieldSlice.sample(field: field, plane: plane, resolution: 96) else {
            return nil
        }
        let bytes = Renderer.sliceTextureBytes(values: sampled.values, mask: sampled.mask,
                                                minValue: sampled.minValue, maxValue: sampled.maxValue,
                                                colormap: colormap)
        let w = sampled.cols, h = sampled.rows
        guard w > 0, h > 0 else { return nil }
        let desc = MTLTextureDescriptor()
        desc.pixelFormat = .rgba8Unorm
        desc.width = w
        desc.height = h
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                    withBytes: bytes, bytesPerRow: w * 4)
        // Cache into the first free slot or append.
        if let free = cachedSliceTextures.firstIndex(where: { $0 == nil }) {
            cachedSliceTextures[free] = tex
            cachedSliceKeys[free] = key
        } else {
            cachedSliceTextures.append(tex)
            cachedSliceKeys.append(key)
        }
        return tex
    }

    // MARK: - Volume slice drawing

    /// Draw enabled volume slices as textured quads in the Metal scene. Composited
    /// with structure/isosurfaces via depth testing. Skips malformed planes and
    /// 2D display modes. Draws after Fermi, before the color plane.
    @discardableResult
    func drawVolumeSlices(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        guard !scene.displayMode.is2D else { return true }
        guard let field = scene.scalarField else { return true }
        let slices = scene.volumeSlices
        guard !slices.isEmpty else { return true }
        // Resize caches to match the slice count.
        if cachedSliceTextures.count != slices.count {
            cachedSliceTextures = [MTLTexture?](repeating: nil, count: slices.count)
            cachedSliceKeys = [SliceTextureKey?](repeating: nil, count: slices.count)
        }
        enc.setRenderPipelineState(texQuadPipeline)
        enc.setVertexBuffer(frameBuffer, offset: 0, index: 2)
        enc.setFragmentSamplerState(texQuadSampler, index: 0)
        for (idx, slice) in slices.enumerated() {
            guard slice.enabled else { continue }
            guard let tex = textureForVolumeSlice(slice, field: field,
                                                  colormap: scene.colorPlaneColormap) else {
                continue
            }
            // Find the cached slice geometry to position the quad.
            guard let cell = scene.cell,
                  let plane = SlicePlane.fromFractional(h: slice.h, k: slice.k, l: slice.l,
                                                         distance: slice.distance, cell: cell),
                  let sampled = FieldSlice.sample(field: field, plane: plane, resolution: 96) else {
                continue
            }
            // Quad corners: origin, origin+vec0*(cols-1), origin+vec1*(rows-1),
            // origin+vec0*(cols-1)+vec1*(rows-1). uv 0...1.
            let o = sampled.origin
            let c01 = o + sampled.vec[0] * Float(sampled.cols - 1)
            let c10 = o + sampled.vec[1] * Float(sampled.rows - 1)
            let c11 = o + sampled.vec[0] * Float(sampled.cols - 1)
                       + sampled.vec[1] * Float(sampled.rows - 1)
            // Two triangles: (o, c01, c10) and (c01, c11, c10).
            let verts: [TexQuadVertex] = [
                TexQuadVertex(pos: SIMD4(o.x, o.y, o.z, 1),   uv: SIMD2(0, 0)),
                TexQuadVertex(pos: SIMD4(c01.x, c01.y, c01.z, 1), uv: SIMD2(1, 0)),
                TexQuadVertex(pos: SIMD4(c10.x, c10.y, c10.z, 1), uv: SIMD2(0, 1)),
                TexQuadVertex(pos: SIMD4(c01.x, c01.y, c01.z, 1), uv: SIMD2(1, 0)),
                TexQuadVertex(pos: SIMD4(c11.x, c11.y, c11.z, 1), uv: SIMD2(1, 1)),
                TexQuadVertex(pos: SIMD4(c10.x, c10.y, c10.z, 1), uv: SIMD2(0, 1)),
            ]
            guard let vb = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<TexQuadVertex>.stride, options: []) else {
                return false
            }
            enc.setVertexBuffer(vb, offset: 0, index: 0)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }
        return true
    }

    // MARK: - Color-plane compositing (2D grid as a textured quad in 3D scene)

    /// Build (or reuse) the RGBA8 texture for the 2D grid composited in the 3D
    /// scene. Row-major grid.values -> flat RGBA8 via the scene's colormap.
    /// Texture cache keyed by (grid storage identity / content, colormap).
    func textureForColorPlane(grid: Grid2D, colormap: Colormap) -> MTLTexture? {
        let flat = grid.values.flatMap { $0 }
        guard !flat.isEmpty else { return nil }
        // Key on the RETAINED flat's base address (stable for the renderer's lifetime),
        // never the transient per-frame flat, whose reused malloc address would alias a
        // stale texture across frames.
        let valueBase = cachedColorPlaneFlat?.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) }
        let key = ColorPlaneTextureKey(cols: grid.cols, rows: grid.rows,
                                       origin: grid.origin, vec0: grid.vec[0], vec1: grid.vec[1],
                                       valueBase: valueBase,
                                       colormapRaw: colormap.rawValue)
        // Hit only when the key matches AND the retained flat's content equals the incoming
        // grid content. Content is compared via CoW storage identity (O(1)) or exact ==
        // when storage differs — rebuilding the texture ONLY on a real content change.
        if cachedColorPlaneKey == key, let tex = cachedColorPlaneTexture,
           sameValueStorage(cachedColorPlaneFlat ?? [], flat) {
            return tex
        }
        // Content changed or first build: encode a fresh texture and retain its flat.
        cachedColorPlaneFlat = flat
        let bytes = Renderer.colorPlaneTextureBytes(grid: grid, colormap: colormap)
        let w = grid.cols, h = grid.rows
        guard w > 0, h > 0 else { return nil }
        let desc = MTLTextureDescriptor()
        desc.pixelFormat = .rgba8Unorm
        desc.width = w
        desc.height = h
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0,
                    withBytes: bytes, bytesPerRow: w * 4)
        cachedColorPlaneTexture = tex
        cachedColorPlaneKey = key
        return tex
    }

    /// Pure helper: convert a 2D grid's values + colormap into RGBA8 bytes.
    /// Row-major grid.values -> flat RGBA8 (all valid, alpha 255).
    static func colorPlaneTextureBytes(grid: Grid2D, colormap: Colormap) -> [UInt8] {
        let w = grid.cols, h = grid.rows
        let range = grid.maxValue - grid.minValue
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        guard range > 1e-9 else {
            let (r, g, b) = colormap.rgb8(grid.minValue)
            for i in 0..<(w * h) {
                let o = i * 4
                bytes[o] = r; bytes[o+1] = g; bytes[o+2] = b; bytes[o+3] = 255
            }
            return bytes
        }
        for row in 0..<h {
            for col in 0..<w {
                let t = (grid.values[row][col] - grid.minValue) / range
                let (r, g, b) = colormap.rgb8(t)
                let o = (row * w + col) * 4
                bytes[o] = r; bytes[o+1] = g; bytes[o+2] = b; bytes[o+3] = 255
            }
        }
        return bytes
    }

    /// Draw the 2D grid as a textured quad in world space inside the Metal scene.
    /// Contours are traced in 3D on the quad when enabled. Only in 3D display modes.
    @discardableResult
    func drawColorPlane3D(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        guard !scene.displayMode.is2D else { return true }
        guard let grid = scene.grid2D, scene.showColorPlane else { return true }
        guard let tex = textureForColorPlane(grid: grid, colormap: scene.colorPlaneColormap) else {
            return true
        }
        // Quad in world space: sample (col,row) at
        //   grid.origin + grid.vec[0]*col/(cols-1) + grid.vec[1]*row/(rows-1)
        let o = grid.origin
        let c01 = o + grid.vec[0] * Float(grid.cols - 1)
        let c10 = o + grid.vec[1] * Float(grid.rows - 1)
        let c11 = o + grid.vec[0] * Float(grid.cols - 1) + grid.vec[1] * Float(grid.rows - 1)
        let verts: [TexQuadVertex] = [
            TexQuadVertex(pos: SIMD4(o.x, o.y, o.z, 1),   uv: SIMD2(0, 0)),
            TexQuadVertex(pos: SIMD4(c01.x, c01.y, c01.z, 1), uv: SIMD2(1, 0)),
            TexQuadVertex(pos: SIMD4(c10.x, c10.y, c10.z, 1), uv: SIMD2(0, 1)),
            TexQuadVertex(pos: SIMD4(c01.x, c01.y, c01.z, 1), uv: SIMD2(1, 0)),
            TexQuadVertex(pos: SIMD4(c11.x, c11.y, c11.z, 1), uv: SIMD2(1, 1)),
            TexQuadVertex(pos: SIMD4(c10.x, c10.y, c10.z, 1), uv: SIMD2(0, 1)),
        ]
        guard let vb = device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<TexQuadVertex>.stride, options: []) else {
            return false
        }
        enc.setRenderPipelineState(texQuadPipeline)
        enc.setVertexBuffer(vb, offset: 0, index: 0)
        enc.setVertexBuffer(frameBuffer, offset: 0, index: 2)
        enc.setFragmentTexture(tex, index: 0)
        enc.setFragmentSamplerState(texQuadSampler, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)

        // Contour lines on top, traced in 3D on the quad.
        if scene.colorPlaneContourEnabled {
            drawColorPlaneContours3D(grid: grid, enc: enc, frameBuffer: frameBuffer)
        }
        return true
    }

    /// Trace contour lines in 3D on the color-plane quad. For each cell use
    /// ColorPlaneView.contourSegments, map cell-local (u,v) to world via the
    /// Grid2D mapping, draw with the existing line pipeline. Bounded: cap total
    /// segments (else skip contour drawing).
    func drawColorPlaneContours3D(grid: Grid2D, enc: MTLRenderCommandEncoder,
                                          frameBuffer: MTLBuffer?) {
        let cols = grid.cols, rows = grid.rows
        guard cols > 1, rows > 1 else { return }
        let levels = ContourConfig.levels(min: grid.minValue, max: grid.maxValue,
                                          count: scene.colorPlaneContourCount)
        guard !levels.isEmpty else { return }
        let maxSegments = 200_000
        // Pre-count segments to avoid exceeding the cap.
        var totalSegs = 0
        for row in 0..<(rows - 1) {
            for col in 0..<(cols - 1) {
                let tl = grid.values[row][col], tr = grid.values[row][col + 1]
                let br = grid.values[row + 1][col + 1], bl = grid.values[row + 1][col]
                for level in levels {
                    totalSegs += ColorPlaneView.contourSegments(tl: tl, tr: tr, br: br, bl: bl, level: level).count
                    if totalSegs > maxSegments { return }
                }
            }
        }
        // Map cell-local (u,v) in [0,1]² to world position.
        func world(u: Float, v: Float) -> SIMD3<Float> {
            return grid.origin + grid.vec[0] * u + grid.vec[1] * v
        }
        var contourVerts: [SIMD3<Float>] = []
        for row in 0..<(rows - 1) {
            for col in 0..<(cols - 1) {
                let tl = grid.values[row][col], tr = grid.values[row][col + 1]
                let br = grid.values[row + 1][col + 1], bl = grid.values[row + 1][col]
                for level in levels {
                    for seg in ColorPlaneView.contourSegments(tl: tl, tr: tr, br: br, bl: bl, level: level) {
                        let fu0 = (Float(col) + seg[0].x) / Float(cols - 1)
                        let fv0 = (Float(row) + seg[0].y) / Float(rows - 1)
                        let fu1 = (Float(col) + seg[1].x) / Float(cols - 1)
                        let fv1 = (Float(row) + seg[1].y) / Float(rows - 1)
                        contourVerts.append(world(u: fu0, v: fv0))
                        contourVerts.append(world(u: fu1, v: fv1))
                    }
                }
            }
        }
        if contourVerts.isEmpty { return }
        _ = drawLineBuffer(contourVerts, color: SIMD3<Float>(1, 1, 1), enc: enc, frameBuffer: frameBuffer)
    }
}
