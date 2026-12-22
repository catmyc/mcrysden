import AppKit
import Metal
import MetalKit
import simd

/// Depth state, vertex layouts and geometry buffers.
extension Renderer {
    /// Depth state for the orientation gizmo: always pass, never write, so the
    /// triad overlays the scene regardless of what was drawn before it.
    static func makeOverlayDepthState(device: MTLDevice) -> MTLDepthStencilState? {
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .always
        d.isDepthWriteEnabled = false
        return device.makeDepthStencilState(descriptor: d)
    }

    /// Depth state for transparent objects: less-equal compare (so a transparent
    /// fragment still shows through opaque geometry in front of it) with depth
    /// writes disabled (so transparent fragments don't occlude each other, letting
    /// back-to-front blending composite them correctly).
    static func makeTransparentDepthState(device: MTLDevice) -> MTLDepthStencilState? {
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .lessEqual
        d.isDepthWriteEnabled = false
        return device.makeDepthStencilState(descriptor: d)
    }

    /// Enable standard alpha blending on a pipeline color attachment. When the
    /// fragment alpha is 1.0 (the default), the blend result is identical to opaque
    /// rendering, so existing output is preserved. Used for scene-object transparency.
    static func enableAlphaBlending(_ attachment: MTLRenderPipelineColorAttachmentDescriptor) {
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .sourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    }

    // MARK: - Depth

    /// Storage modes to try for the depth render target, best-first. macOS normally
    /// uses GPU-private depth; shared is the compatibility fallback.
    static let depthStorageFallbacks: [MTLStorageMode] = [.private, .shared]

    /// Best storage mode the device accepts for a `.depth32Float` render target.
    static func preferredDepthStorageMode(device: MTLDevice) -> MTLStorageMode? {
        let probe = MTLTextureDescriptor()
        probe.pixelFormat = MTLPixelFormat.depth32Float
        probe.width = 1; probe.height = 1
        probe.usage = .renderTarget
        for mode in depthStorageFallbacks {
            probe.storageMode = mode
            if device.makeTexture(descriptor: probe) != nil { return mode }
        }
        return nil
    }

    func ensureDepthTexture(width: Int, height: Int) -> Bool {
        if depthTextureSize.0 == width, depthTextureSize.1 == height, depthTexture != nil { return true }
        depthTexture = nil
        let d = MTLTextureDescriptor()
        d.pixelFormat = depthPixelFormat
        d.width = width; d.height = height
        d.usage = .renderTarget
        for mode in Renderer.depthStorageFallbacks {
            d.storageMode = mode
            if let texture = device.makeTexture(descriptor: d) {
                depthTexture = texture
                break
            }
        }
        depthTextureSize = (width, height)
        return depthTexture != nil
    }

    /// Authoritative scene depth state: less-than compare, write enabled. Cached
    /// at init (see `depthStencilState`); this factory exists so init can build it
    /// the same way as `makeOverlayDepthState`.
    static func makeDepthStencilState(device: MTLDevice) -> MTLDepthStencilState? {
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .less
        d.isDepthWriteEnabled = true
        return device.makeDepthStencilState(descriptor: d)
    }

    /// Depth state for the BZ k-path route overlay. `.lessEqual` compare (route
    /// geometry shares the landmarks' depth, so strict `.less` would drop it) with
    /// depth writes disabled (the scene's depth buffer — written by structure/faces —
    /// must remain authoritative so the route still occludes/is-occluded correctly).
    static func makeRouteDepthState(device: MTLDevice) -> MTLDepthStencilState? {
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .lessEqual
        d.isDepthWriteEnabled = false
        return device.makeDepthStencilState(descriptor: d)
    }

    // MARK: - Vertex descriptors

    static func makeAtomVertexDescriptor() -> MTLVertexDescriptor {
        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float3
        vd.attributes[0].offset = 0
        vd.attributes[0].bufferIndex = 0
        vd.attributes[1].format = .float3
        vd.attributes[1].offset = MemoryLayout<SIMD3<Float>>.stride
        vd.attributes[1].bufferIndex = 0
        vd.layouts[0].stride = MemoryLayout<SIMD3<Float>>.stride * 2
        return vd
    }

    static func makeLineVertexDescriptor() -> MTLVertexDescriptor {
        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float3
        vd.attributes[0].offset = 0
        vd.attributes[0].bufferIndex = 0
        vd.layouts[0].stride = MemoryLayout<SIMD3<Float>>.stride
        return vd
    }

    // --- Vertex descriptors for the OTHER agent's added pipelines ----------------
    // These mirror the shader vertex structs declared in shaderSource (Flat2DIn,
    // PolyIn, GradIn) so their pipelines set up in init() can bind. Pure plumbing
    // — no shader/draw logic is touched.

    /// Flat2DIn: float2 position @0, float2 local @1, float3 color @2.
    ///
    /// The Swift vertex buffer packs position + local as two float2 (16 bytes)
    /// followed by r/g/b as three *bare* Float (12 bytes), so the real stride is
    /// 28. We must not round the color up to a SIMD3 stride (16) — Metal would
    /// then advance 32 bytes per vertex and read garbage after the first atom,
    /// blowing each tiny screen-space quad into a huge corrupted triangle.
    static func makeFlat2DVertexDescriptor() -> MTLVertexDescriptor {
        let vd = MTLVertexDescriptor()
        let float2Stride = MemoryLayout<SIMD2<Float>>.stride   // 8
        let colorStride = MemoryLayout<Float>.stride * 3       // 12 (3 bare Floats)
        vd.attributes[0].format = .float2
        vd.attributes[0].offset = 0
        vd.attributes[0].bufferIndex = 0
        vd.attributes[1].format = .float2
        vd.attributes[1].offset = float2Stride               // 8
        vd.attributes[1].bufferIndex = 0
        vd.attributes[2].format = .float3
        vd.attributes[2].offset = float2Stride * 2            // 16
        vd.attributes[2].bufferIndex = 0
        vd.layouts[0].stride = float2Stride * 2 + colorStride // 28
        return vd
    }

    /// PolyIn: float3 position @0, float3 normal @1, float3 color @2.
    ///
    /// The Swift vertex buffer packs each attribute as 3 *bare* Float (12 bytes),
    /// not SIMD3 (16). Offsets 0/12/24, stride 36 — matching the packed `V`
    /// struct in drawPolyhedral. Using SIMD3 stride (48) here would misalign
    /// every vertex after the first.
    static func makePolyVertexDescriptor() -> MTLVertexDescriptor {
        let vd = MTLVertexDescriptor()
        let s = MemoryLayout<Float>.stride * 3   // 12 (3 bare Floats)
        vd.attributes[0].format = .float3
        vd.attributes[0].offset = 0
        vd.attributes[0].bufferIndex = 0
        vd.attributes[1].format = .float3
        vd.attributes[1].offset = s             // 12
        vd.attributes[1].bufferIndex = 0
        vd.attributes[2].format = .float3
        vd.attributes[2].offset = s * 2         // 24
        vd.attributes[2].bufferIndex = 0
        vd.layouts[0].stride = s * 3            // 36
        return vd
    }

    /// GradIn: float2 position @0 only (fullscreen NDC quad).
    static func makeGradVertexDescriptor() -> MTLVertexDescriptor {
        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float2
        vd.attributes[0].offset = 0
        vd.attributes[0].bufferIndex = 0
        vd.layouts[0].stride = MemoryLayout<SIMD2<Float>>.stride
        return vd
    }

    /// TexQuadIn: float4 position @0 (world-space xyz + w=1), float2 uv @1.
    /// float4 is 16 bytes, float2 is 8 bytes; SIMD4 forces 16-byte alignment,
    /// so the struct stride is 32 (8 bytes tail padding), not 24.
    struct TexQuadVertex { var pos: SIMD4<Float>; var uv: SIMD2<Float> }

    static func makeTexQuadVertexDescriptor() -> MTLVertexDescriptor {
        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float4
        vd.attributes[0].offset = 0
        vd.attributes[0].bufferIndex = 0
        vd.attributes[1].format = .float2
        vd.attributes[1].offset = MemoryLayout<SIMD4<Float>>.stride  // 16
        vd.attributes[1].bufferIndex = 0
        vd.layouts[0].stride = MemoryLayout<TexQuadVertex>.stride  // 32
        return vd
    }

    /// Two triangles covering NDC (-1…1) for the gradient/2D fullscreen pass.
    static func makeQuadBuffer(_ device: MTLDevice) -> MTLBuffer? {
        let verts: [SIMD2<Float>] = [
            SIMD2(-1, -1), SIMD2( 1, -1), SIMD2(-1,  1),
            SIMD2(-1,  1), SIMD2( 1, -1), SIMD2( 1,  1),
        ]
        return device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<SIMD2<Float>>.stride, options: [])
    }

    /// BgImageIn / MergeIn: float2 position @0 (NDC -1…1), float2 uv @1.
    /// float2 is 8 bytes; stride = 16.
    static func makeBgQuadVertexDescriptor() -> MTLVertexDescriptor {
        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float2
        vd.attributes[0].offset = 0
        vd.attributes[0].bufferIndex = 0
        vd.attributes[1].format = .float2
        vd.attributes[1].offset = MemoryLayout<SIMD2<Float>>.stride  // 8
        vd.attributes[1].bufferIndex = 0
        vd.layouts[0].stride = MemoryLayout<SIMD2<Float>>.stride * 2  // 16
        return vd
    }

    /// Two triangles covering NDC (-1…1) with uv 0…1 for the anaglyph-merge
    /// fullscreen pass. The v mapping is INVERTED relative to a naive 0…1: in
    /// Metal, texture row 0 (v=0) is the TOP of the image, but NDC y=-1 is the
    /// BOTTOM of the screen. So screen-bottom (NDC -1) must sample the texture's
    /// bottom row (v=1), and screen-top (NDC +1) must sample the texture's top
    /// row (v=0). Without this flip the merged anaglyph output would render
    /// vertically upside-down.
    static func makeBgQuadBuffer(_ device: MTLDevice) -> MTLBuffer? {
        struct V { var pos: SIMD2<Float>; var uv: SIMD2<Float> }
        let verts: [V] = [
            V(pos: SIMD2(-1, -1), uv: SIMD2(0, 1)),
            V(pos: SIMD2( 1, -1), uv: SIMD2(1, 1)),
            V(pos: SIMD2(-1,  1), uv: SIMD2(0, 0)),
            V(pos: SIMD2(-1,  1), uv: SIMD2(0, 0)),
            V(pos: SIMD2( 1, -1), uv: SIMD2(1, 1)),
            V(pos: SIMD2( 1,  1), uv: SIMD2(1, 0)),
        ]
        return device.makeBuffer(bytes: verts, length: verts.count * MemoryLayout<V>.stride, options: [])
    }

    // MARK: - Tessellation rebuild

    /// Rebuild the shared sphere/cylinder geometry when `scene.tessellationFactor`
    /// changes. Keyed by factor so it runs at most once per change, never per
    /// frame. factor 0 keeps the legacy fixed counts (sphere 12/20, cylinder 12).
    func rebuildGeometryIfNeeded() {
        let k = scene.tessellationFactor
        if k == tessellationBuiltFactor { return }
        tessellationBuiltFactor = k
        let sphereLat: Int, sphereLon: Int, cylRad: Int
        if k <= 0 {
            sphereLat = 12; sphereLon = 20; cylRad = 12
        } else {
            // Clamp lat >= 4 and lon >= 6 so small k (e.g. k = 1) can't produce a
            // degenerate sphere (a single lat band collapses to a point/line).
            sphereLat = max(4, min(k, 72))
            sphereLon = max(6, min(2 * k + 4, 72))
            cylRad = max(3, min(k, 48))
        }
        let sMesh = Geometry.unitSphere(latSegments: sphereLat, lonSegments: sphereLon)
        let cMesh = Geometry.unitCylinder(radialSegments: cylRad)
        guard
            let svb = Renderer.makeInterleavedBuffer(device, mesh: sMesh),
            let sib = device.makeBuffer(bytes: sMesh.indices,
                                       length: sMesh.indices.count * MemoryLayout<UInt16>.stride,
                                       options: []),
            let cvb = Renderer.makeInterleavedBuffer(device, mesh: cMesh),
            let cib = device.makeBuffer(bytes: cMesh.indices,
                                       length: cMesh.indices.count * MemoryLayout<UInt16>.stride,
                                       options: [])
        else { return }
        sphereMesh = sMesh; sphereVB = svb; sphereIB = sib
        cylinderMesh = cMesh; cylinderVB = cvb; cylinderIB = cib
    }

    // MARK: - Buffers

    static func makeInterleavedBuffer(_ device: MTLDevice, mesh: Mesh) -> MTLBuffer? {
        let stride = MemoryLayout<SIMD3<Float>>.stride * 2
        guard let buf = device.makeBuffer(length: mesh.positions.count * stride, options: []) else {
            return nil
        }
        let p = buf.contents().assumingMemoryBound(to: Float.self)
        for i in 0..<mesh.positions.count {
            let pos = mesh.positions[i], nrm = mesh.normals[i]
            p[i * 8 + 0] = pos.x; p[i * 8 + 1] = pos.y; p[i * 8 + 2] = pos.z
            p[i * 8 + 4] = nrm.x; p[i * 8 + 5] = nrm.y; p[i * 8 + 6] = nrm.z
        }
        return buf
    }
}
