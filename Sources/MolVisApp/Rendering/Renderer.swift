import Metal
import MetalKit
import simd

// GPUMirror of the Metal InstanceData layout. Metal's float3 in a struct reserves
// 16 bytes (3 floats + 4-byte tail pad), so radius lands at offset 80, not 76.
// We align by using a 16-byte float4 for color on BOTH sides, eliminating the
// ambiguity entirely. The shader consumes color.rgb.
struct InstanceData { var model: float4x4; var color: SIMD4<Float>; var radius: Float; var metalness: Float; var aoFactor: Float; var shadowFactor: Float }

/// Per-frame uniforms shared by every pipeline. Laid out to match the Metal
/// `FrameData` struct EXACTLY (float3 slots occupy 16 bytes with tail padding,
/// matching SIMD3<Float> on the CPU side). The ambient/diffuse/specular/shininess
/// slots were appended AFTER lightDir (never inserted before it) so the line and
/// gizmo pipelines — which only read view/proj/lightDir — still compile and bind.
struct FrameData {
    var view: float4x4
    var proj: float4x4
    var lightDir: SIMD3<Float>   // world-space direction of the camera-relative light
    var ambient: Float           // material.ambient
    var diffuse: Float           // material.diffuse
    var specular: Float          // material.specular weight
    var shininess: Float         // material.shininess exponent
    var eyePos: SIMD3<Float>     // world-space camera position (for the specular term)
    // Appended rendering-quality fields (byte-compatible: inserted after eyePos)
    var lineWidth: Float         // scene line width in pixels (1 = original 1px)
    var opacity: Float           // scene-object opacity 0...1 (1 = opaque)
    var depthCueingStrength: Float // 0 = off; >0 fades distant fragments toward bg
    var fogNear: Float           // view-space depth at which cueing begins
    var fogFar: Float            // view-space depth at which cueing is full
    var aoStrength: Float        // 0 = off; >0 applies per-instance AO factor
    var shadowStrength: Float    // 0 = off; >0 applies per-instance shadow factor
    var backgroundColor: SIMD3<Float> // bg color depth cueing fades toward
}

enum RenderError: Error { case makeCommandQueue, makeFunction, makeBuffer, makePipeline }

/// The lock-bearing render core. `encode(to:target:viewport:camera:)` is the
/// single code path used by on-screen (MTKView) and offscreen (PNG export) alike.
final class Renderer: NSObject {
    let device: MTLDevice

    let commandQueue: MTLCommandQueue

    var atomPipeline: MTLRenderPipelineState

    var linePipeline: MTLRenderPipelineState

    var flat2DPipeline: MTLRenderPipelineState   // unlit screen-space quads (2D atoms)

    var polyPipeline: MTLRenderPipelineState     // flat-shaded polyhedron triangles

    var gradPipeline: MTLRenderPipelineState     // fullscreen gradient quad

    var thickLinePipeline: MTLRenderPipelineState // expanded-NDC quad lines (configurable width)

    var texQuadPipeline: MTLRenderPipelineState    // textured quad (volume slices + color plane compositing)

    let texQuadSampler: MTLSamplerState            // linear/clamp sampler for slice/color-plane textures

    var bgImagePipeline: MTLRenderPipelineState    // fullscreen background image quad (screen-space NDC)

    var mergePipeline: MTLRenderPipelineState     // anaglyph dual-eye merge

    let bgQuadVB: MTLBuffer                       // NDC quad with uv for the anaglyph-merge pass (v-inverted; see makeBgQuadBuffer)

    let library: MTLLibrary

    /// MSAA sample count for offscreen export rendering. nil → the scene's
    /// configured `msaaSampleCount` is used (so live rendering honors the
    /// Appearance-sidebar picker). Set explicitly for an export override.
    var msaaSampleCount: Int? = nil

    var msaaPipelineCache: [Int: (atom: MTLRenderPipelineState, line: MTLRenderPipelineState,
                                          flat2D: MTLRenderPipelineState, poly: MTLRenderPipelineState,
                                          grad: MTLRenderPipelineState, thickLine: MTLRenderPipelineState,
                                          texQuad: MTLRenderPipelineState, bgImage: MTLRenderPipelineState)] = [:]

    var msaaColorTexture: MTLTexture?

    var msaaColorTextureKey: (w: Int, h: Int, samples: Int) = (0, 0, 0)

    var msaaDepthTexture: MTLTexture?

    var msaaDepthTextureKey: (w: Int, h: Int, samples: Int) = (0, 0, 0)

    // MARK: - Background image cache

    /// Loaded + decoded background image texture, cached per (path, device).
    /// nil when no image is loaded or the load failed (the renderer falls back
    /// to the solid/gradient background — never crashes, never fails the frame).
    var cachedBgImageTexture: MTLTexture?

    var cachedBgImagePath: String?

    var cachedBgImageDevice: MTLDevice?

    /// Cached background-image quad buffer + the key it was built for, so the
    /// per-frame draw does not allocate a new MTLBuffer every call. Key is
    /// (image width, image height, view width, view height) — the uv crop
    /// depends on both the image and viewport aspect ratios.
    var cachedBgQuadBuffer: MTLBuffer?

    var cachedBgQuadKey: (imgW: Int, imgH: Int, viewW: Int, viewH: Int) = (0, 0, 0, 0)

    // MARK: - Anaglyph eye textures

    /// Intermediate single-sample textures for the two anaglyph eye views.
    /// Sized to the target; recreated when dimensions change.
    var leftEyeTexture: MTLTexture?

    var rightEyeTexture: MTLTexture?

    var eyeTextureSize: (w: Int, h: Int) = (0, 0)

    let overlayDepthState: MTLDepthStencilState?

    let depthStencilState: MTLDepthStencilState?

    /// Depth state for transparent objects: less-equal compare with no depth write.
    let transparentDepthState: MTLDepthStencilState?

    /// Depth state for the BZ k-path route overlay: less-than-or-equal compare with
    /// DEPTH WRITES DISABLED. Route segments/nodes share the BZ landmarks' depth, so
    /// a strict `.less` compare can drop equal-depth route fragments behind the white
    /// landmarks drawn moments earlier. `.lessEqual` lets the selected route overlay
    /// those coincident lines while still respecting scene occlusion (unlike
    /// `.always`). Switched in only while drawing the route overlay; the main
    /// depthStencilState is restored immediately after so isosurfaces/Fermi surfaces
    /// keep their existing depth behavior. Required: the route overlay cannot render
    /// without it, so init fails (throws) if the device cannot create it rather than
    /// silently leaving the route invisible.
    let routeDepthState: MTLDepthStencilState

    var lastW: Int = 0, lastH: Int = 0    // viewport size from last encode()

    var sphereMesh: Mesh

    var cylinderMesh: Mesh

    let coneMesh: Mesh

    var sphereVB: MTLBuffer

    var sphereIB: MTLBuffer

    var cylinderVB: MTLBuffer

    var cylinderIB: MTLBuffer

    let coneVB: MTLBuffer

    let coneIB: MTLBuffer

    let quadVB: MTLBuffer                    // 2 triangles covering NDC

    var tessellationBuiltFactor = 0

    var depthPixelFormat: MTLPixelFormat = .depth32Float

    var depthTexture: MTLTexture?

    var depthTextureSize: (Int, Int) = (0, 0)

    var scene: Scene = Scene() {
        /// Invalidate only caches whose inputs changed; see `invalidateCaches`.
        didSet { invalidateCaches(old: oldValue) }
    }

    var currentCamera = Camera()

    /// Runtime-only atom coloring inputs. These are intentionally renderer state,
    /// not Scene state, so coordination coloring is never persisted.
    var coordinationNumbers: [Int] = []

    var showCoordinationColors: Bool = false

    /// Runtime-only displacement arrows from a two-structure comparison
    /// (start, vector in Å), installed by the controller; drawn at 1:1 scale.
    var displacementArrows: [(start: SIMD3<Float>, vector: SIMD3<Float>)] = []

    var showDisplacementArrows: Bool = false

    /// Runtime-only trajectory trail vertices in Å. When `showTrajectoryTrails` is
    /// true and the array is non-empty, consecutive pairs of vertices are drawn as
    /// thin line segments (a magenta trail). Non-persisted render-only state.
    var trajectoryTrails: [SIMD3<Float>] = []

    var showTrajectoryTrails: Bool = false

    /// Cached coordination/slab arrays for the active color scheme, plus the
    /// max |distance| needed by `.distanceProportional` (precomputed once so the
    /// per-atom loop doesn't re-scan). Rebuilt only when `schemeFingerprint()`
    /// changes, so camera-only frames pay nothing.
    var cachedSchemeMetrics: SchemeMetrics?

    /// Fingerprint the scheme metrics were last built against.
    var cachedSchemeMetricsFP: UInt64 = 0

    // Brillouin-zone cache. The BZ depends only on the conventional cell + its base
    // atoms, which are static across render frames, so build it ONCE and reuse.
    // Without this, drawBrillouinZone rebuilds an O(m^3) Wigner-Seitz cell every
    // frame; a large G-star (GaAsH, ~164 vectors) makes mouse-drag seconds-laggy.
    var cachedBZ: BrillouinZone?

    var bzBuilt = false          // true once build() has run (even if it returned nil)

    var bzRebuildCount = 0

    // Landmark candidates derived from the cached BZ. `bz.candidates()` does scale
    // conversion, O(n²) de-duplication, sorting and labelling — far cheaper than the
    // BZ build but still worth computing ONCE per cached BZ, not every frame. Nil
    // until the first build; an empty list negative-caches a nil BZ. Route-only
    // scene changes leave this untouched (invalidation keys on cell/baseAtoms).
    var cachedCandidates: [BZCandidate]?

    var bzCandidateComputeCount = 0

    // Large white BZ-landmark crosses are clutter on the inactive overlay, so they
    // draw only while the user is editing the k-path on the BZ (kept in sync with
    // SideBarState.editKPathOnBZ by MainWindowController.syncFromState). Non-persisted:
    // a pure render toggle, not part of Scene. Defaults off.
    var showBZLandmarks = false

    /// Index of the route node to highlight in the BZ viewport (mirrors the
    /// sidebar's selected route node), or nil for no highlight. Non-persisted:
    /// a pure render toggle kept in sync by MainWindowController, like
    /// `showBZLandmarks`. Compared against the per-frame node index in
    /// `drawKPathRoute`, so an out-of-range value is simply not drawn.
    var selectedKPathNode: Int? = nil

    var background: MTLClearColor = MTLClearColorMake(0, 0, 0, 1)

    /// Optional clear-color override for exports; when set, encode uses it instead
    /// of deriving the clear color from the scene background. Reset to nil after use.
    var clearColorOverride: MTLClearColor?

    /// Renderer-owned token for the current scalar field. Bumped in
    /// `invalidateCaches` exactly when the iso field's content, geometry, or iso
    /// level change — so two frames built against the SAME cacheable field share a
    /// generation, while any content change yields a new one and forces a rebuild.
    ///
    /// Content changes are detected exactly (no hashing) via CoW storage-identity:
    /// `ScalarField.values` is immutable and Swift Array is copy-on-write, so two
    /// arrays sharing a storage base address hold identical content. See
    /// `sameValueStorage`. A freed-and-reused buffer address cannot alias a stale
    /// value because the base-address check is exact, not probabilistic.
    var scalarFieldGeneration: UInt64 = 1

    /// Renderer-owned token for volume-slice textures. Bumped ONLY when the scalar
    /// field's geometry or content change — NOT when the iso level or clip plane
    /// change. The iso shell cache keys off `scalarFieldGeneration` (which does
    /// include iso/clip), but slice textures are sampled directly from the field
    /// (`FieldSlice.sample` ignores isoLevel and clip), so dragging the iso slider
    /// or editing clip planes must NOT rebuild them. Keeping the tokens separate
    /// lets iso edits refresh the shells while slice textures stay cached.
    var sliceFieldGeneration: UInt64 = 1

    /// Test-only seam: when false, the next per-frame buffer allocation in
    /// `encode` fails, exercising the makeBuffer → encode → exporter failure path
    /// deterministically (CI Metal allocations never fail on their own). Reset to
    /// true after use. Not consulted anywhere except the frame-buffer allocation.
    static var forceNextBufferAllocationSuccess = true

    /// Last computed world-space light direction, cached from the most recent
    /// `encode()` frame. Used as the light vector for the AO/shadow neighbor
    /// search in `computeAOShadowFactors()` and as part of that cache's key (so
    /// the AO/shadow field is rebuilt when the light orbit changes).
    var currentLightDir: SIMD3<Float> = normalize(SIMD3<Float>(0.3, 0.8, 0.5))

    /// Fill a FrameData from the current scene's lighting + camera. Centralised so
    /// the main-encode and gizmo-encode paths stay byte-for-byte in sync. The
    /// sidebar's azimuth/elevation describe a camera-space light, which is
    /// transformed into world space so orbiting the structure changes which
    /// surfaces face the viewer-fixed light.
    static func makeFrame(view: float4x4, proj: float4x4, lighting: Lighting, eye: SIMD3<Float>,
                          backgroundColor: SIMD3<Float> = SIMD3<Float>(0, 0, 0)) -> FrameData {
        let az = lighting.azimuth * .pi / 180.0
        let el = lighting.elevation * .pi / 180.0
        let cel = cos(el)
        let viewLight = SIMD3<Float>(cel * cos(az), cel * sin(az), sin(el))
        let lightDir = normalize((view.transpose * SIMD4<Float>(viewLight, 0)).xyz)
        return FrameData(view: view, proj: proj, lightDir: lightDir,
                         ambient: lighting.ambient, diffuse: lighting.diffuse,
                         specular: lighting.specular, shininess: lighting.shininess,
                         eyePos: eye,
                         lineWidth: 1.0, opacity: 1.0,
                         depthCueingStrength: 0.0, fogNear: 0.0, fogFar: 0.0,
                         aoStrength: 0.0, shadowStrength: 0.0,
                         backgroundColor: backgroundColor)
    }

    /// Resolve the multi-light rig to a single world-space light direction: the
    /// brightest enabled light wins. Returns nil when `scene.lights` is empty so
    /// the caller keeps the legacy single-light path byte-identical. The per-light
    /// color is parsed but applied only as an intensity scale here; full per-light
    /// tinting requires the optional multi-light shader path.
    func multiLightDir(view: float4x4) -> (dir: SIMD3<Float>, intensity: Float)? {
        let enabled = scene.lights.filter { $0.enabled }
        guard !enabled.isEmpty else { return nil }
        guard let brightest = enabled.max(by: { $0.intensity < $1.intensity }) else { return nil }
        let az = brightest.azimuth * .pi / 180.0
        let el = brightest.elevation * .pi / 180.0
        let cel = cos(el)
        let viewLight = SIMD3<Float>(cel * cos(az), cel * sin(az), sin(el))
        let dir = normalize((view.transpose * SIMD4<Float>(viewLight, 0)).xyz)
        let intensity = max(0.0, min(brightest.intensity, 4.0))
        return (dir, intensity)
    }

    /// Parse a "#rrggbb" (or "rrggbb") hex string into an MTLClearColor. Named for
    /// the call sites in encode() that switch the clear color by background type.
    /// Falls back to black on malformed input.
    static func MTLClearColorFromString(_ hex: String) -> MTLClearColor {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else {
            return MTLClearColorMake(0, 0, 0, 1)
        }
        return MTLClearColorMake(Double((v >> 16) & 0xFF) / 255.0,
                                 Double((v >> 8) & 0xFF) / 255.0,
                                 Double(v & 0xFF) / 255.0, 1)
    }

    /// Parse a "#rrggbb" (or "rrggbb") hex string into a linear 0…1 SIMD3<Float>.
    /// Falls back to mid-grey on malformed input so a bad hex never yields black
    /// indistinguishable from a deliberately-chosen color.
    static func float3FromHex(_ hex: String) -> SIMD3<Float> {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return SIMD3<Float>(0.5, 0.5, 0.5) }
        return SIMD3<Float>(Float((v >> 16) & 0xFF) / 255.0,
                           Float((v >> 8) & 0xFF) / 255.0,
                           Float(v & 0xFF) / 255.0)
    }

    init(device: MTLDevice) throws {
        self.device = device
        guard let q = device.makeCommandQueue() else { throw RenderError.makeCommandQueue }
        self.commandQueue = q

        let lib = try device.makeLibrary(source: Renderer.shaderSource, options: nil)
        self.library = lib
        guard
            let v = lib.makeFunction(name: "v_main"),
            let f = lib.makeFunction(name: "f_main"),
            let lv = lib.makeFunction(name: "lv_main"),
            let lf = lib.makeFunction(name: "lf_main"),
            let f2v = lib.makeFunction(name: "flat2D_v"),
            let f2f = lib.makeFunction(name: "flat2D_f"),
            let pv = lib.makeFunction(name: "poly_v"),
            let pf = lib.makeFunction(name: "poly_f"),
            let gv = lib.makeFunction(name: "grad_v"),
            let gf = lib.makeFunction(name: "grad_f"),
            let tlv = lib.makeFunction(name: "thickLine_v"),
            let tlf = lib.makeFunction(name: "thickLine_f"),
            let _ = lib.makeFunction(name: "texQuad_v"),
            let _ = lib.makeFunction(name: "texQuad_f"),
            let bgv = lib.makeFunction(name: "bgImage_v"),
            let bgf = lib.makeFunction(name: "bgImage_f"),
            let mgv = lib.makeFunction(name: "merge_v"),
            let mgf = lib.makeFunction(name: "merge_f")
        else { throw RenderError.makeFunction }

        // Atom/bond pipeline — lit instanced spheres/cylinders/cones.
        // Blending enabled for transparency: opacity=1.0 result is identical to opaque.
        let atomVD = Renderer.makeAtomVertexDescriptor()
        let atomPD = MTLRenderPipelineDescriptor()
        atomPD.vertexFunction = v
        atomPD.fragmentFunction = f
        atomPD.vertexDescriptor = atomVD
        atomPD.colorAttachments[0].pixelFormat = .rgba8Unorm
        atomPD.depthAttachmentPixelFormat = depthPixelFormat
        Renderer.enableAlphaBlending(atomPD.colorAttachments[0])
        self.atomPipeline = try device.makeRenderPipelineState(descriptor: atomPD)

        // Line pipeline — 1px strokes (cell frame, axes, gizmo labels, measurements).
        // Blending enabled for scene-object transparency: when opacity = 1.0 the
        // blend result is identical to opaque, so default output is preserved.
        let lineVD = Renderer.makeLineVertexDescriptor()
        let linePD = MTLRenderPipelineDescriptor()
        linePD.vertexFunction = lv
        linePD.fragmentFunction = lf
        linePD.vertexDescriptor = lineVD
        linePD.colorAttachments[0].pixelFormat = .rgba8Unorm
        linePD.depthAttachmentPixelFormat = depthPixelFormat
        Renderer.enableAlphaBlending(linePD.colorAttachments[0])
        self.linePipeline = try device.makeRenderPipelineState(descriptor: linePD)

        // 2D flat pipeline — unlit screen-space quads (2D atoms as filled discs).
        let flatVD = Renderer.makeFlat2DVertexDescriptor()
        let flatPD = MTLRenderPipelineDescriptor()
        flatPD.vertexFunction = f2v
        flatPD.fragmentFunction = f2f
        flatPD.vertexDescriptor = flatVD
        flatPD.colorAttachments[0].pixelFormat = .rgba8Unorm
        flatPD.depthAttachmentPixelFormat = depthPixelFormat
        Renderer.enableAlphaBlending(flatPD.colorAttachments[0])
        self.flat2DPipeline = try device.makeRenderPipelineState(descriptor: flatPD)

        // Polyhedron pipeline — flat-shaded Voronoi-like cells lit by the same
        // Blinn-Phong model as the atoms (reuses shade()).
        let polyVD = Renderer.makePolyVertexDescriptor()
        let polyPD = MTLRenderPipelineDescriptor()
        polyPD.vertexFunction = pv
        polyPD.fragmentFunction = pf
        polyPD.vertexDescriptor = polyVD
        polyPD.colorAttachments[0].pixelFormat = .rgba8Unorm
        polyPD.depthAttachmentPixelFormat = depthPixelFormat
        Renderer.enableAlphaBlending(polyPD.colorAttachments[0])
        self.polyPipeline = try device.makeRenderPipelineState(descriptor: polyPD)

        // Gradient pipeline — fullscreen vertical gradient drawn behind the scene.
        let gradVD = Renderer.makeGradVertexDescriptor()
        let gradPD = MTLRenderPipelineDescriptor()
        gradPD.vertexFunction = gv
        gradPD.fragmentFunction = gf
        gradPD.vertexDescriptor = gradVD
        gradPD.colorAttachments[0].pixelFormat = .rgba8Unorm
        gradPD.depthAttachmentPixelFormat = depthPixelFormat
        self.gradPipeline = try device.makeRenderPipelineState(descriptor: gradPD)

        // Thick line pipeline — expanded-NDC quad lines for configurable width.
        // Blending enabled for scene-object transparency.
        let thickVD = Renderer.makeLineVertexDescriptor()
        let thickPD = MTLRenderPipelineDescriptor()
        thickPD.vertexFunction = tlv
        thickPD.fragmentFunction = tlf
        thickPD.vertexDescriptor = thickVD
        thickPD.colorAttachments[0].pixelFormat = .rgba8Unorm
        thickPD.depthAttachmentPixelFormat = depthPixelFormat
        Renderer.enableAlphaBlending(thickPD.colorAttachments[0])
        self.thickLinePipeline = try device.makeRenderPipelineState(descriptor: thickPD)

        // Textured-quad pipeline: samples an RGBA8 texture for volume slices and
        // color-plane compositing. Depth-tested so the quad composites correctly
        // with structure/isosurfaces.
        guard let tqv = library.makeFunction(name: "texQuad_v"),
              let tqf = library.makeFunction(name: "texQuad_f")
        else { throw RenderError.makeFunction }
        let texQuadVD = Renderer.makeTexQuadVertexDescriptor()
        let texQuadPD = MTLRenderPipelineDescriptor()
        texQuadPD.vertexFunction = tqv
        texQuadPD.fragmentFunction = tqf
        texQuadPD.vertexDescriptor = texQuadVD
        texQuadPD.colorAttachments[0].pixelFormat = .rgba8Unorm
        texQuadPD.depthAttachmentPixelFormat = depthPixelFormat
        Renderer.enableAlphaBlending(texQuadPD.colorAttachments[0])
        self.texQuadPipeline = try device.makeRenderPipelineState(descriptor: texQuadPD)

        // Background-image pipeline: fullscreen screen-space NDC quad that
        // samples the loaded image texture. Depth-tested (always-pass state is
        // set at draw time) so it composites as the backdrop.
        let bgVD = Renderer.makeBgQuadVertexDescriptor()
        let bgPD = MTLRenderPipelineDescriptor()
        bgPD.vertexFunction = bgv
        bgPD.fragmentFunction = bgf
        bgPD.vertexDescriptor = bgVD
        bgPD.colorAttachments[0].pixelFormat = .rgba8Unorm
        bgPD.depthAttachmentPixelFormat = depthPixelFormat
        Renderer.enableAlphaBlending(bgPD.colorAttachments[0])
        self.bgImagePipeline = try device.makeRenderPipelineState(descriptor: bgPD)

        // Anaglyph merge pipeline: combines two eye textures via per-channel
        // masks. Screen-space NDC quad, no depth test.
        let mergeVD = Renderer.makeBgQuadVertexDescriptor()
        let mergePD = MTLRenderPipelineDescriptor()
        mergePD.vertexFunction = mgv
        mergePD.fragmentFunction = mgf
        mergePD.vertexDescriptor = mergeVD
        mergePD.colorAttachments[0].pixelFormat = .rgba8Unorm
        mergePD.depthAttachmentPixelFormat = depthPixelFormat
        self.mergePipeline = try device.makeRenderPipelineState(descriptor: mergePD)

        // Linear/clamp sampler for slice/color-plane textures.
        let samplerDesc = MTLSamplerDescriptor()
        samplerDesc.minFilter = .linear
        samplerDesc.magFilter = .linear
        samplerDesc.sAddressMode = .clampToEdge
        samplerDesc.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDesc) else {
            throw RenderError.makeBuffer
        }
        self.texQuadSampler = sampler

        self.sphereMesh = Geometry.unitSphere()
        self.cylinderMesh = Geometry.unitCylinder()
        self.coneMesh = Geometry.unitCone()
        guard
            let svb = Renderer.makeInterleavedBuffer(device, mesh: sphereMesh),
            let sib = device.makeBuffer(bytes: sphereMesh.indices,
                                       length: sphereMesh.indices.count * MemoryLayout<UInt16>.stride,
                                       options: []),
            let cvb = Renderer.makeInterleavedBuffer(device, mesh: cylinderMesh),
            let cib = device.makeBuffer(bytes: cylinderMesh.indices,
                                       length: cylinderMesh.indices.count * MemoryLayout<UInt16>.stride,
                                       options: []),
            let gvb = Renderer.makeInterleavedBuffer(device, mesh: coneMesh),
            let gib = device.makeBuffer(bytes: coneMesh.indices,
                                       length: coneMesh.indices.count * MemoryLayout<UInt16>.stride,
                                       options: []),
            let qvb = Renderer.makeQuadBuffer(device),
            let bqb = Renderer.makeBgQuadBuffer(device)
        else { throw RenderError.makeBuffer }
        self.sphereVB = svb
        self.sphereIB = sib
        self.cylinderVB = cvb
        self.cylinderIB = cib
        self.coneVB = gvb
        self.coneIB = gib
        self.quadVB = qvb
        self.bgQuadVB = bqb
        self.overlayDepthState = Renderer.makeOverlayDepthState(device: device)
        self.depthStencilState = Renderer.makeDepthStencilState(device: device)
        // Transparent depth state: less-equal compare with NO depth write. Lets
        // transparent objects composite back-to-front without occluding each
        // other via the depth buffer (which would drop later fragments).
        self.transparentDepthState = Renderer.makeTransparentDepthState(device: device)
        // The route overlay cannot render without this state, so fail init (rather
        // than silently leaving the route invisible) if the device rejects it.
        guard let routeDepthState = Renderer.makeRouteDepthState(device: device) else {
            throw RenderError.makeBuffer
        }
        self.routeDepthState = routeDepthState
    }

    // MARK: - Lock-bearing encode API

    /// Render the scene for one frame. Returns false if no render command encoder
    /// could be created (e.g. the command buffer/texture is invalid) — callers
    /// that write output must treat a false return as failure rather than a
    /// successful blank frame.
    @discardableResult
    func encode(to commandBuffer: MTLCommandBuffer, target: MTLTexture,
                viewport: MTLViewport, camera: Camera) -> Bool {
        let w = target.width, h = target.height
        lastW = w; lastH = h
        let aspect = h > 0 ? Float(w) / Float(h) : 1.0

        // v1 simplification for 2D modes: orthographic projection looking
        // down +Z with no rotation. Renderer2D sets the same fields on its
        // camera copy before calling; doing it here keeps encode self-contained.
        var cam = camera
        if scene.displayMode.is2D {
            cam.rotation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            cam.perspective = false
        }

        // Background color for depth cueing: derive from the scene background so
        // distant fragments fade toward what's already drawn.
        let bgColor: SIMD3<Float>
        if let override = clearColorOverride {
            bgColor = SIMD3<Float>(Float(override.red), Float(override.green), Float(override.blue))
        } else if scene.backgroundType == .gradient_top {
            bgColor = Renderer.float3FromHex(scene.backgroundBottom)
        } else {
            bgColor = Renderer.float3FromHex(scene.background)
        }
        // Depth-cueing range from the framing sphere.
        let sceneRadius = scene.boundingSphereRadius()
        let camDist = simd_length(cam.eyePosition() - sceneCentroid())
        let fogNear = max(0.1, camDist - sceneRadius * 1.5)
        let fogFar = camDist + sceneRadius * 2.0
        var frame = Renderer.makeFrame(view: cam.viewMatrix(),
                                       proj: cam.projectionMatrix(aspect: aspect),
                                       lighting: scene.lighting,
                                       eye: cam.eyePosition(),
                                       backgroundColor: bgColor)
        frame.lineWidth = scene.lineWidth
        frame.opacity = scene.opacity
        frame.depthCueingStrength = scene.depthCueingStrength
        frame.fogNear = fogNear
        frame.fogFar = fogFar
        frame.aoStrength = scene.aoStrength
        frame.shadowStrength = scene.shadowStrength
        // Multi-light rig: when configured, override the single-light direction
        // with the brightest enabled light (intensity scales the diffuse term).
        if let light = multiLightDir(view: cam.viewMatrix()) {
            frame.lightDir = light.dir
            frame.diffuse = min(scene.lighting.diffuse * light.intensity, 1.0)
        }
        // Sync the world-space light direction for the AO/shadow cache key.
        currentLightDir = frame.lightDir
        if !Renderer.forceNextBufferAllocationSuccess {
            Renderer.forceNextBufferAllocationSuccess = true
            return false
        }
        guard let frameBuffer = device.makeBuffer(bytes: &frame, length: MemoryLayout<FrameData>.stride, options: []) else { return false }

        // Resolve the effective MSAA count: the explicit runtime/export override
        // (`msaaSampleCount`) when set, otherwise the scene's configured count,
        // resolved to the highest device-supported value <= the request among
        // 8/4/2/1. A count of 1 preserves the exact original single-sample path
        // below; >1 routes through the MSAA resolve path.
        let effectiveCount = effectiveMSAACount

        // Anaglyph stereo: render the scene twice from offset eye cameras and
        // merge via per-channel masks. Off by default, so existing rendering is
        // byte-identical. The anaglyph path is fully self-contained here.
        if scene.anaglyphMode != .off {
            return encodeAnaglyph(to: commandBuffer, target: target, viewport: viewport,
                                  cam: cam, w: w, h: h, effectiveCount: effectiveCount)
        }
        if effectiveCount > 1 {
            return encodeMSAA(to: commandBuffer, target: target, viewport: viewport,
                              cam: cam, frameBuffer: frameBuffer, w: w, h: h,
                              sampleCount: effectiveCount)
        }

        guard ensureDepthTexture(width: w, height: h) else { return false }

        // Clear color: explicit override (for exports) takes priority, else derive
        // from the current background type + hex so sidebar edits apply immediately.
        let clearColor: MTLClearColor
        if let override = clearColorOverride {
            clearColor = override
        } else {
            clearColor = scene.backgroundType == .gradient_top
                ? Renderer.MTLClearColorFromString(scene.backgroundBottom)
                : Renderer.MTLClearColorFromString(scene.background)
        }

        let desc = MTLRenderPassDescriptor()
        desc.colorAttachments[0].texture = target
        desc.colorAttachments[0].loadAction = .clear
        desc.colorAttachments[0].storeAction = .store
        desc.colorAttachments[0].clearColor = clearColor
        if let depthTexture {
            desc.depthAttachment.texture = depthTexture
            desc.depthAttachment.loadAction = .clear
            desc.depthAttachment.storeAction = .dontCare
            desc.depthAttachment.clearDepth = 1.0
        }

        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: desc) else { return false }
        enc.setViewport(viewport)
        enc.setCullMode(.none)
        // Standard less-than depth test for the scene. The gradient pass (below)
        // and the gizmo/measurements both swap this to an overlay state of their
        // own and restore it, so this is the authoritative default. The state is
        // cached at init; if it could not be created, disable rendering rather than
        // submit a frame with no depth test.
        guard let depthStencilState else { enc.endEncoding(); return false }
        enc.setDepthStencilState(depthStencilState)

        guard drawScene(enc: enc, frameBuffer: frameBuffer, w: w, h: h, cam: cam) else { enc.endEncoding(); return false }

        enc.endEncoding()
        return true
    }

    /// Shared draw sequence for both the single-sample and MSAA paths. Kept in
    /// one place so the two paths produce identical scene content — only the
    /// render target, resolve, and pipeline sample counts differ.
    @discardableResult
    func drawScene(enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?,
                           w: Int, h: Int, cam: Camera) -> Bool {
        // Rebuild shared sphere/cylinder geometry if the tessellation factor
        // changed (no-op when unchanged, so this is cheap every frame).
        rebuildGeometryIfNeeded()

        // Structure-cull flags for this frame (display-only; empty in 2D or when
        // no clip plane is active). Computed once and shared by the draw paths.
        frameStructureCull = scene.displayMode.is2D ? [] : structureCullFlags()
        // Translational-asymmetric-unit filter: with no supercell, keep only atoms
        // whose fractional coords lie inside the base cell.
        if scene.repetitionMode == .asymmetricUnit,
           scene.superCell.total <= 1, let cell = scene.cell {
            let eps: Float = 1e-4
            frameRepetitionCull = scene.atoms.map { a in
                guard let f = scene.fractionalCoord(a.coord),
                      f.x.isFinite, f.y.isFinite, f.z.isFinite else { return true }
                return f.x < -eps || f.x > 1 - eps || f.y < -eps || f.y > 1 - eps || f.z < -eps || f.z > 1 - eps
            }
        } else {
            frameRepetitionCull = []
        }

        // Image backdrop: drawn FIRST, before all geometry, with no depth
        // write so it sits behind everything. Suppressed during exports with an
        // explicit clearColorOverride. Falls back silently to solid/gradient on
        // any load failure (currentBackgroundImageTexture returns nil).
        if scene.backgroundType == .image && clearColorOverride == nil,
           let tex = currentBackgroundImageTexture() {
            drawBackgroundImage(enc, texture: tex, w: w, h: h)
        }

        // Vertical-gradient backdrop. Suppressed during exports with an explicit
        // clearColorOverride so transparent/custom backgrounds render as configured.
        if scene.backgroundType == .gradient_top && clearColorOverride == nil {
            drawGradient(enc)
        }

        // The atomic structure (atoms/bonds/polyhedra) can be hidden so the user
        // can focus on the cell frame, axes, or Brillouin-zone overlay. The
        // frame/axes/BZ branches below draw regardless.
        if scene.showStructure {
            // Translucent ordering (finding 6): when the structure itself is
            // transparent, draw the molecular surface FIRST so the unified
            // back-to-front atom/bond pass alpha-overs it correctly. (The surface
            // is a single bulk mesh, so it can't share the per-atom blend queue;
            // drawing it first is the pragmatic approximation.)
            if scene.opacity < 1.0, !scene.displayMode.is2D {
                guard drawMolecularSurface(enc, frameBuffer: frameBuffer) else { return false }
            }
            if scene.displayMode.is2D {
                // Transparent 2D: disable depth writes so flat atoms/bonds blend.
                if scene.opacity < 1.0, let tds = transparentDepthState {
                    enc.setDepthStencilState(tds)
                    defer { enc.setDepthStencilState(depthStencilState) }
                    guard drawAtoms2D(enc, frameBuffer: frameBuffer, w: w, h: h) else { return false }
                    guard drawBonds2D(enc, frameBuffer: frameBuffer) else { return false }
                } else {
                    guard drawAtoms2D(enc, frameBuffer: frameBuffer, w: w, h: h) else { return false }
                    guard drawBonds2D(enc, frameBuffer: frameBuffer) else { return false }
                }
            } else if scene.displayMode == .polyhedral {
                // Transparent polyhedra: sort cells back-to-front by centroid
                // depth and disable depth writes so blending composites correctly.
                if scene.opacity < 1.0 {
                    guard drawPolyhedralTransparent(enc: enc, frameBuffer: frameBuffer) else { return false }
                } else {
                    guard drawPolyhedral(enc, frameBuffer: frameBuffer) else { return false }
                }
            } else if scene.opacity < 1.0 {
                // Transparent path: unified back-to-front sorting across atoms
                // and bonds with depth writes disabled, so blending composites
                // correctly regardless of draw order.
                guard drawTransparentStructure(enc: enc, frameBuffer: frameBuffer) else { return false }
            } else {
                guard drawAtoms(enc, frameBuffer: frameBuffer) else { return false }
                guard drawBonds(enc, frameBuffer: frameBuffer) else { return false }
            }
            if !scene.displayMode.is2D {
                guard drawForceArrows(enc, frameBuffer: frameBuffer) else { return false }
            }
            // Displacement arrows draw in every display mode (including 2D)
            // using the shared line pipeline; still gated by showStructure above.
            guard drawDisplacementArrows(enc, frameBuffer: frameBuffer) else { return false }
            guard drawTrajectoryTrails(enc, frameBuffer: frameBuffer) else { return false }
            if !scene.displayMode.is2D {
                guard drawHbonds(enc, frameBuffer: frameBuffer) else { return false }
            }
        }

        // Opaque-case surface draw. The transparent case is handled at the top of
        // the showStructure block (drawn before the structure) so it isn't drawn
        // twice. Hide with `showStructure` off and skip in 2D modes.
        if scene.showStructure && scene.opacity >= 1.0, !scene.displayMode.is2D {
            guard drawMolecularSurface(enc, frameBuffer: frameBuffer) else { return false }
        }

        guard drawCell(enc, frameBuffer: frameBuffer) else { return false }

        if scene.showBrillouinZone {
            guard drawBrillouinZone(enc, frameBuffer: frameBuffer) else { return false }
        }

        guard drawIsosurface(enc, frameBuffer: frameBuffer) else { return false }
        guard drawFermiSurface(enc, frameBuffer: frameBuffer) else { return false }

        // Volume slices: textured quads composited with structure via depth testing.
        guard drawVolumeSlices(enc, frameBuffer: frameBuffer) else { return false }

        // Color-plane compositing: 2D grid as a textured quad in the 3D scene
        // (replaces the old fullscreen canvas swap). Drawn after slices so it sits
        // on top if overlapping.
        guard drawColorPlane3D(enc, frameBuffer: frameBuffer) else { return false }

        if scene.showAxes {
            guard drawOrientationGizmo(enc, camera: cam, w: w, h: h) else { return false }
        }

        guard drawMeasurements(enc, frameBuffer: frameBuffer) else { return false }
        return true
    }

    /// MSAA render path: render into a private multisample color texture and
    /// resolve into the caller's single-sample target. The depth texture and
    /// all pipelines match the effective sample count.
    @discardableResult
    func encodeMSAA(to commandBuffer: MTLCommandBuffer, target: MTLTexture,
                            viewport: MTLViewport, cam: Camera, frameBuffer: MTLBuffer,
                            w: Int, h: Int, sampleCount: Int) -> Bool {
        // Lazily build (and cache) MSAA pipelines for this sample count. Failure
        // here is an allocation failure — surface it as a failed encode.
        guard makeMSAAPipelines(sampleCount: sampleCount) else { return false }
        let pipelines = msaaPipelineCache[sampleCount]!

        // Cache-bounded multisample color + depth attachments keyed by dimensions
        // and sample count. Allocation failure surfaces as a failed encode.
        guard let msaaColor = ensureMSAAColorTexture(width: w, height: h, sampleCount: sampleCount) else { return false }
        guard let msaaDepth = ensureMSAADepthTexture(width: w, height: h, sampleCount: sampleCount) else { return false }

        // Swap the active pipelines to the MSAA variants for the duration of this
        // encode, then restore the originals. The shared drawScene() references
        // the ivars directly, so it transparently uses the MSAA pipelines.
        let saved = (atomPipeline, linePipeline, flat2DPipeline, polyPipeline, gradPipeline, thickLinePipeline, texQuadPipeline, bgImagePipeline)
        defer { atomPipeline = saved.0; linePipeline = saved.1; flat2DPipeline = saved.2; polyPipeline = saved.3; gradPipeline = saved.4; thickLinePipeline = saved.5; texQuadPipeline = saved.6; bgImagePipeline = saved.7 }
        atomPipeline = pipelines.atom
        linePipeline = pipelines.line
        flat2DPipeline = pipelines.flat2D
        polyPipeline = pipelines.poly
        gradPipeline = pipelines.grad
        thickLinePipeline = pipelines.thickLine
        texQuadPipeline = pipelines.texQuad
        bgImagePipeline = pipelines.bgImage

        let clearColor: MTLClearColor
        if let override = clearColorOverride {
            clearColor = override
        } else {
            clearColor = scene.backgroundType == .gradient_top
                ? Renderer.MTLClearColorFromString(scene.backgroundBottom)
                : Renderer.MTLClearColorFromString(scene.background)
        }

        let desc = MTLRenderPassDescriptor()
        desc.colorAttachments[0].texture = msaaColor
        desc.colorAttachments[0].resolveTexture = target
        desc.colorAttachments[0].loadAction = .clear
        desc.colorAttachments[0].storeAction = .multisampleResolve
        desc.colorAttachments[0].clearColor = clearColor
        desc.depthAttachment.texture = msaaDepth
        desc.depthAttachment.loadAction = .clear
        desc.depthAttachment.storeAction = .dontCare
        desc.depthAttachment.clearDepth = 1.0

        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: desc) else { return false }
        enc.setViewport(viewport)
        enc.setCullMode(.none)
        guard let depthStencilState else { enc.endEncoding(); return false }
        enc.setDepthStencilState(depthStencilState)

        guard drawScene(enc: enc, frameBuffer: frameBuffer, w: w, h: h, cam: cam) else { enc.endEncoding(); return false }

        enc.endEncoding()
        return true
    }

    // MARK: - Atoms

    /// Per-atom AO/shadow factors from neighbor geometry. Bounded deterministic
    /// approximations using uniform spatial bins. Returns unity immediately when
    /// both effects are disabled (strength 0). Enforces global + per-atom caps
    /// so it never hangs at the supercell limit.
    var cachedAOShadowFactors: (ao: [Float], shadow: [Float])? = nil

    var cachedAOShadowKey: (atoms: Int, coords: [SIMD3<Float>], aoQuality: Int,
                                    shadowQuality: Int, aoEnabled: Bool, shadowEnabled: Bool,
                                    lightDir: SIMD3<UInt32>)? = nil

    struct DistanceCellCacheKey: Equatable {
        let a: SIMD3<UInt32>
        let b: SIMD3<UInt32>
        let c: SIMD3<UInt32>
    }

    struct DistanceLineCacheKey: Equatable {
        let mode: String
        let selectedAtoms: [Int]
        let source: SIMD3<UInt32>
        let target: SIMD3<UInt32>
        let cell: DistanceCellCacheKey?
        let periodicDim: Int
        let resultMode: String
        let resultAtomIndices: [Int]
        let resultValue: UInt32
        let resultSummary: String
    }

    // Per-shell isosurface cache (index 0 = outside/sign>0, 1 = inside/sign<0).
    // Polyhedral cache: reuses vertex buffer across camera-only frames.
    var cachedPolyBuffer: MTLBuffer?

    var cachedPolyVertexCount: Int = 0

    var cachedPolyKey: (atoms: [Atom], bonds: [Bond], selected: [Int],
                                coordinationNumbers: [Int], showCoordinationColors: Bool,
                                atomColorScheme: AtomColorScheme, atomScale: Float,
                                elementOverridesFP: UInt64)?

    // Transparent polyhedral cache: the world-space triangle geometry is static
    // (camera-independent), so per-atom triangle lists are cached keyed exactly like
    // the opaque polyhedral cache. Per frame, only the structure clip cull is applied
    // and the visible triangles are depth-sorted + repacked — the expensive
    // polyhedronFaces/normal/color work is done once per cache key, not per frame.
    var cachedTransparentPoly: TransparentPolyCache?

    struct PolyVert { var x: Float; var y: Float; var z: Float; var nx: Float; var ny: Float; var nz: Float; var r: Float; var g: Float; var b: Float }

    struct TransparentTri { var v0: PolyVert; var v1: PolyVert; var v2: PolyVert; var centroid: SIMD3<Float> }

    struct TransparentPolyCache {
        var atoms: [Atom]
        var bonds: [Bond]
        var selected: [Int]
        var coordinationNumbers: [Int]
        var showCoordinationColors: Bool
        var atomColorScheme: AtomColorScheme
        var atomScale: Float
        var elementOverridesFP: UInt64
        // atomTris[i] holds the static triangles built from atom i's neighbors; empty
        // for atoms with too few neighbors. Per-frame culling skips whole atoms.
        var atomTris: [[TransparentTri]]
    }

    // One-entry distance cache. An optional vertex array distinguishes a cached
    // malformed-geometry failure from an uncached key, so failed periodic solves
    // are not retried on every camera redraw.
    var cachedDistanceLineKey: DistanceLineCacheKey?

    var cachedDistanceLineVertices: [SIMD3<Float>]?

    var distanceLineResolveCount = 0

    var cachedIsoBuffers: [MTLBuffer?] = []

    var cachedIsoKeys: [IsoCacheKey?] = []

    var cachedIsoTriangleCounts: [Int] = []

    /// Snapshot of the iso spec list + clip plane at the last rebuild, so a spec
    /// list or clip change triggers a full shell rebuild (the dynamic caches
    /// can't resize from a fixed key comparison alone).
    var cachedIsoSpecSignature: [IsoSurfaceSpec] = []

    var cachedIsoClip: ClipPlane?

    var isoRebuildCount = 0

    // MARK: - Fermi surface (multi-band isosurface at the Fermi level)

    /// Per-band Fermi-surface mesh cache. One slot per source band, INCLUDING a
    /// nil/no-crossing band (`triangleCount == 0`). Keeping nil slots means the
    /// slot count always equals `fs.bands.count`, so the rebuild guard fires only
    /// when the band COUNT changes — a noncrossing band no longer forces a
    /// rebuild every frame. The previous `[MTLBuffer]` dropped nils via
    /// `compactMap`, shrinking the count and defeating the guard.
    var cachedFermiBuffers: [MTLBuffer?] = []

    /// Clip signature at the last Fermi rebuild; when it changes the per-band
    /// buffers are rebuilt so the clipped meshes refresh.
    var cachedFermiClip: ClipPlane?

    /// Per-atom structure-cull flags for the current drawScene pass. Empty when no
    /// structure clip is active (or in 2D modes). Recomputed at the top of drawScene.
    var frameStructureCull: [Bool] = []

    /// Translational-asymmetric-unit cull flags for this frame. True means the atom
    /// lies outside the base cell and must be dropped. Empty (no culling) unless
    /// `repetitionMode == .translationalAsymmetricUnit` with no supercell.
    var frameRepetitionCull: [Bool] = []

    // MARK: - Molecular (solvent-accessible) surface cache

    /// Cached GPU mesh for the molecular surface, keyed by (atom fingerprint,
    /// probe radius, color, opacity). Rebuilt only when its inputs change.
    var cachedMolSurface: MolSurfaceCache?

    struct MolSurfaceCache {
        var atomFP: UInt64
        var elementOverridesFP: UInt64
        var probeRadius: Float
        var color: SIMD3<Float>
        var opacity: Float
        var vertexBuffer: MTLBuffer
        var indexBuffer: MTLBuffer
        var indexCount: Int
    }

    // MARK: - Volume slice texture cache

    /// One cached slice texture per enabled VolumeSlice. The key is
    /// (field generation, slice params, colormap) so a change to any of those
    /// rebuilds the texture. Nil textures are not cached (malformed planes are
    /// skipped every frame).
    var cachedSliceTextures: [MTLTexture?] = []

    var cachedSliceKeys: [SliceTextureKey?] = []

    /// Color-plane (2D grid) compositing texture cache. One slot, keyed by the grid
    /// geometry + colormap + the base address of the RETAINED flat copy (stable for the
    /// renderer's lifetime — never the transient per-frame flat, whose reused malloc
    /// address would alias a stale texture). A cache hit also requires the retained flat's
    /// content to equal the incoming grid content, compared via CoW storage identity or
    /// exact == against the retained copy.
    var cachedColorPlaneTexture: MTLTexture?

    var cachedColorPlaneKey: ColorPlaneTextureKey?

    var cachedColorPlaneFlat: [Float]?

    /// Instrumentation: rebuild count, reset with the cache, asserted by tests.
    var fermiRebuildCount = 0
}

// MARK: - MTKViewDelegate (stub; Task 7 wires gestures)

extension Renderer: MTKViewDelegate {
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { /* track size if needed */ }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable, let cb = commandQueue.makeCommandBuffer() else { return }
        let vp = MTLViewport(originX: 0, originY: 0,
                             width: Double(view.drawableSize.width),
                             height: Double(view.drawableSize.height),
                             znear: 0, zfar: 1)
        let ok = encode(to: cb, target: drawable.texture, viewport: vp, camera: currentCamera)
        if ok { cb.present(drawable) }
        cb.commit()
    }
}
