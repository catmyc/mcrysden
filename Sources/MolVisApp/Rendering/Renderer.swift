import Metal
import MetalKit
import simd

/// Uniforms of one view, shared by every pipeline. The layout must match the Metal
/// `FrameData` struct byte for byte (`SIMD3<Float>` and `float3` both take 16 bytes).
struct FrameData {
    var view: float4x4
    var proj: float4x4
    var ambient: Float           // material.ambient
    var diffuse: Float           // material.diffuse
    var specular: Float          // material.specular weight
    var shininess: Float         // material.shininess exponent
    var eyePos: SIMD3<Float>     // world-space camera position (for the specular term)
    // Appended rendering-quality fields (byte-compatible: inserted after eyePos)
    var lineWidth: Float         // scene line width in pixels
    var opacity: Float           // opacity of the layer being drawn, 0...1
    var depthCueingStrength: Float // 0 = off; >0 fades distant fragments toward bg
    var fogNear: Float           // view-space depth at which cueing begins
    var fogFar: Float            // view-space depth at which cueing is full
    var aoStrength: Float        // 0 = off; how much neighbors darken an atom
    var shadowStrength: Float    // 0 = off; 1 = no light of the first lamp in shadows
    var backgroundColor: SIMD3<Float> // bg color depth cueing fades toward
}

enum RenderError: Error {
    case makeCommandQueue, makeFunction, makeBuffer, makePipeline, makeTexture, makeEncoder
    /// A surface has more triangles than the limit; drawing part of it would mislead.
    case surfaceTooLarge
}

/// Draws a scene with Metal. `encode(to:target:viewport:camera:)` is the single
/// render path: the window, image files and the picture inside vector files all
/// use it.
///
/// Everything derived from the scene is kept in `buffers` until something it
/// depends on changes, so moving the camera only costs a few draw calls.
final class Renderer: NSObject {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let depthStates: DepthStates
    let sampler: MTLSamplerState
    let roundMeshes: RoundMeshes
    let gizmoMeshes: GizmoMeshes

    // MARK: Input

    var scene = Scene() {
        didSet { dropStaleBuffers(old: oldValue) }
    }

    var currentCamera = Camera()

    /// Sample count to use instead of the scene's, for exports.
    var msaaSampleCount: Int?

    /// Color kept by the controller for its canvas. Frames are cleared with the
    /// scene's own background.
    var background: MTLClearColor = MTLClearColorMake(0, 0, 0, 1)

    /// Replaces the scene's background in exports.
    var clearColorOverride: MTLClearColor?

    /// Coordination numbers of the scene's atoms, shown as colors on request.
    var coordinationNumbers: [Int] = [] {
        didSet { if coordinationNumbers != oldValue { buffers.dropColors() } }
    }

    var showCoordinationColors = false {
        didSet { if showCoordinationColors != oldValue { buffers.dropColors() } }
    }

    /// Displacements from a comparison of two structures, drawn to scale in Å.
    var displacementArrows: [(start: SIMD3<Float>, vector: SIMD3<Float>)] = [] {
        didSet { buffers.displacementArrows = nil }
    }

    var showDisplacementArrows = false

    /// Collects the lines of the next picture, for vector files.
    var lineRecorder: LineRecorder?

    /// Pairs of consecutive points become the segments of the trajectory trails.
    var trajectoryTrails: [SIMD3<Float>] = [] {
        didSet { if trajectoryTrails != oldValue { buffers.trails = nil } }
    }

    var showTrajectoryTrails = false

    /// Marks the points that can be picked while a k-path is edited.
    var showBZLandmarks = false

    /// Node of the k-path to highlight. A value outside the path highlights nothing.
    var selectedKPathNode: Int? {
        didSet { if selectedKPathNode != oldValue { buffers.zoneLines = nil } }
    }

    // MARK: Derived data

    var buffers = SceneBuffers()

    /// Pictures for the window that the GPU has not finished. Changed on the main thread only.
    private(set) var picturesInFlight = 0

    private var depthAttachment = Attachment()
    private var resolvedDepth = Attachment()
    private var multisampleAttachment = Attachment()
    var shadowAttachment = Attachment()
    /// Takes the place of the shadow map while there is none; it is never read.
    private var emptyShadowMap = Attachment()
    var eyeAttachments = [Attachment(), Attachment()]

    init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw RenderError.makeCommandQueue }
        commandQueue = queue
        depthStates = try DepthStates(device: device)
        roundMeshes = RoundMeshes(device: device)
        gizmoMeshes = try GizmoMeshes(device: device)
        let descriptor = MTLSamplerDescriptor()
        descriptor.minFilter = .linear
        descriptor.magFilter = .linear
        guard let sampler = device.makeSamplerState(descriptor: descriptor) else { throw RenderError.makePipeline }
        self.sampler = sampler
        // Report a missing or broken pipeline here, not when the first frame is drawn.
        _ = try RenderPipelines.shared(device: device, sampleCount: 1)
        super.init()
    }

    // MARK: Frames

    /// What the last frame left out, as a sentence for the user; nil if it is complete.
    var problem: String?

    /// Receives `problem` when a frame in a window starts to leave something out.
    var onProblem: ((String) -> Void)?

    /// Records one frame. Returns false when it could not be drawn completely;
    /// callers that write files must report that instead of saving a wrong image.
    @discardableResult
    func encode(to commandBuffer: MTLCommandBuffer, target: MTLTexture,
                viewport: MTLViewport, camera: Camera) -> Bool {
        problem = nil
        let camera = camera.drawn(as: scene.displayMode)
        do {
            if scene.anaglyphMode != .off, !scene.atoms.isEmpty {
                try encodeAnaglyph(to: commandBuffer, target: target, viewport: viewport, camera: camera)
            } else {
                try encodeView(to: commandBuffer, target: target, viewport: viewport, camera: camera)
            }
        } catch {
            problem = "The picture could not be drawn (\(error))."
        }
        return problem == nil
    }

    /// Draws the scene once, seen from `camera`.
    func encodeView(to commandBuffer: MTLCommandBuffer, target: MTLTexture,
                    viewport: MTLViewport, camera: Camera) throws {
        let samples = effectiveMSAACount
        let pipelines = try RenderPipelines.shared(device: device, sampleCount: samples)
        let descriptor = try makePassDescriptor(target: target, sampleCount: samples)
        let aspect = target.height > 0 ? Float(target.width) / Float(target.height) : 1
        let frame = try makeFrame(camera: camera, aspect: aspect)
        let directions = lights(view: frame.view)
        let lighting = LightSet(lights: directions, shadow: try makeShadowMap(commandBuffer, light: directions.first))
        let empty = try emptyShadowMap.texture(device, format: RenderPipelines.depthFormat, width: 1, height: 1,
                                               sampleCount: 1, isRead: true)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            throw RenderError.makeEncoder
        }
        let pass = ViewPass(encoder: encoder, pipelines: pipelines, sampleCount: samples,
                            viewport: viewport, camera: camera, frame: frame)
        do {
            defer { encoder.endEncoding() }
            encoder.setViewport(viewport)
            encoder.setDepthStencilState(depthStates.solid)
            encoder.setFragmentTexture(lighting.shadow?.texture ?? empty, index: 1)
            pass.bind(frame)
            pass.bind(lighting)
            try drawScene(pass)
            if scene.showAxes { drawOrientationGizmo(pass, lights: lighting.lights) }
        }
        let depth = descriptor.depthAttachment!
        if let lineRecorder, let distances = depth.resolveTexture ?? depth.texture {
            try lineRecorder.copyDistances(from: distances, commandBuffer)
        }
    }

    private func makePassDescriptor(target: MTLTexture, sampleCount: Int) throws -> MTLRenderPassDescriptor {
        let width = target.width, height = target.height
        let descriptor = MTLRenderPassDescriptor()
        let color = descriptor.colorAttachments[0]!
        color.loadAction = .clear
        color.clearColor = clearColor
        if sampleCount > 1 {
            color.texture = try multisampleAttachment.texture(device, format: RenderPipelines.colorFormat, width: width,
                                                              height: height, sampleCount: sampleCount)
            color.resolveTexture = target
            color.storeAction = .multisampleResolve
        } else {
            color.texture = target
            color.storeAction = .store
        }
        let depth = descriptor.depthAttachment!
        depth.texture = try depthAttachment.texture(device, format: RenderPipelines.depthFormat, width: width,
                                                    height: height, sampleCount: sampleCount)
        depth.loadAction = .clear
        depth.clearDepth = 1
        depth.storeAction = .dontCare
        guard lineRecorder != nil else { return descriptor }
        if sampleCount > 1 {
            depth.resolveTexture = try resolvedDepth.texture(device, format: RenderPipelines.depthFormat, width: width,
                                                             height: height, sampleCount: 1)
            depth.storeAction = .multisampleResolve
        } else {
            depth.storeAction = .store
        }
        return descriptor
    }

    /// Color the frame starts with; distant objects fade towards it as well.
    private var clearColor: MTLClearColor {
        if let clearColorOverride { return clearColorOverride }
        let hex = scene.backgroundType == .gradient_top ? scene.backgroundBottom : scene.background
        let color = ColorUtil.hexColor(hex) ?? .zero
        return MTLClearColor(red: Double(color.x), green: Double(color.y), blue: Double(color.z), alpha: 1)
    }

    /// Sample count of the next frame: the export's choice or the scene's, lowered
    /// to what the device supports.
    var effectiveMSAACount: Int {
        let requested = msaaSampleCount ?? scene.msaaSampleCount
        let supported = [8, 4, 2].first { $0 <= requested && device.supportsTextureSampleCount($0) }
        return supported ?? 1
    }

    // MARK: Uniforms

    /// Uniforms for the scene's material seen through the given matrices.
    static func makeFrame(view: float4x4, proj: float4x4, lighting: Lighting, eye: SIMD3<Float>,
                          backgroundColor: SIMD3<Float> = SIMD3<Float>(0, 0, 0)) -> FrameData {
        FrameData(view: view, proj: proj, ambient: lighting.ambient, diffuse: lighting.diffuse,
                  specular: lighting.specular, shininess: lighting.shininess, eyePos: eye,
                  lineWidth: 1, opacity: 1, depthCueingStrength: 0, fogNear: 0, fogFar: 1,
                  aoStrength: 0, shadowStrength: 0, backgroundColor: backgroundColor)
    }

    private func makeFrame(camera: Camera, aspect: Float) throws -> FrameData {
        let view = camera.viewMatrix()
        let background = clearColor
        let backdrop = SIMD3<Float>(Float(background.red), Float(background.green), Float(background.blue))
        var frame = Renderer.makeFrame(view: view, proj: camera.projectionMatrix(aspect: aspect),
                                       lighting: scene.lighting, eye: camera.eyePosition(),
                                       backgroundColor: backdrop)
        frame.lineWidth = scene.lineWidth
        frame.depthCueingStrength = scene.depthCueingStrength
        frame.aoStrength = scene.aoStrength
        frame.shadowStrength = scene.shadowStrength
        // Depth cueing starts at the front of the scene and is complete at its back.
        let bounds = try drawnBounds()
        let middle = -(view * SIMD4<Float>(bounds.center, 1)).z
        frame.fogNear = middle - bounds.radius
        frame.fogFar = middle + max(bounds.radius, 0.01)
        return frame
    }

    /// Encloses the drawn atoms, or everything if there are data grids as well.
    private func drawnBounds() throws -> SceneBounds {
        let hasGrid = scene.scalarField != nil || scene.fermiSurface != nil || scene.grid2D != nil
        guard let atoms = try structureBuffers().bounds else { return sceneBounds }
        guard hasGrid else { return atoms }
        let all = sceneBounds
        let reach = simd_distance(all.center, atoms.center) + atoms.radius
        return SceneBounds(center: all.center, radius: max(all.radius, reach))
    }

    // MARK: Scene

    private func drawScene(_ pass: ViewPass) throws {
        drawBackground(pass)
        let isSolid = scene.opacity >= 1
        if isSolid { try drawSolids(pass) }
        if scene.showStructure { try drawStructureOverlays(pass) }
        try drawCell(pass)
        if scene.showBrillouinZone { try drawBrillouinZone(pass) }
        try drawVolumeSlices(pass)
        try drawColorPlane(pass)
        // See-through layers blend with what is behind them, so they come last.
        if !isSolid { try drawSolids(pass) }
        if scene.showStructure { try drawMolecularSurface(pass) }
        try drawMeasurements(pass)
    }

    /// The parts of the scene that `Scene.opacity` applies to.
    private func drawSolids(_ pass: ViewPass) throws {
        if scene.showStructure {
            try drawLayer(pass, opacity: scene.opacity, drawStructure)
        }
        try drawIsosurfaces(pass)
        try drawFermiSurface(pass)
    }

    func drawStructure(_ pass: ViewPass) throws {
        if scene.displayMode.is2D {
            try drawFlatStructure(pass)
        } else if scene.displayMode == .polyhedral {
            try drawPolyhedra(pass)
        } else {
            try drawAtoms(pass)
            try drawBonds(pass)
        }
    }

    private func drawStructureOverlays(_ pass: ViewPass) throws {
        try drawDisplacementArrows(pass)
        try drawTrajectoryTrails(pass)
        guard !scene.displayMode.is2D else { return }
        try drawForceArrows(pass)
        try drawHydrogenBonds(pass)
    }

    /// Draws solids with the given opacity as one see-through layer. A first pass
    /// finds the nearest surface and the second blends only that one, so the result
    /// does not depend on the drawing order and bond ends inside atoms stay hidden.
    func drawLayer(_ pass: ViewPass, opacity: Float, _ draw: (ViewPass) throws -> Void) throws {
        guard opacity < 1 else { return try draw(pass) }
        var depthPass = pass
        depthPass.pipelines = try RenderPipelines.shared(device: device, sampleCount: pass.sampleCount, purpose: .depth)
        try draw(depthPass)
        var frame = pass.frame
        frame.opacity = opacity
        pass.bind(frame)
        pass.encoder.setDepthStencilState(depthStates.blend)
        try draw(pass)
        pass.encoder.setDepthStencilState(depthStates.solid)
        pass.bind(pass.frame)
    }
}

/// One view while it is recorded: the encoder and what the draw functions need.
struct ViewPass {
    let encoder: MTLRenderCommandEncoder
    var pipelines: RenderPipelines
    let sampleCount: Int
    let viewport: MTLViewport
    let camera: Camera
    let frame: FrameData

    var viewportSize: SIMD2<Float> { SIMD2(Float(viewport.width), Float(viewport.height)) }

    /// Makes `frame` the uniforms of all following draw calls.
    func bind(_ frame: FrameData) {
        var frame = frame
        encoder.setVertexBytes(&frame, length: MemoryLayout<FrameData>.stride, index: 2)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<FrameData>.stride, index: 2)
    }

    /// Makes `lights` the lights of all following draw calls.
    func bind(_ lights: LightSet) {
        let values = lights.packed
        encoder.setFragmentBytes(values, length: values.count * MemoryLayout<SIMD4<Float>>.stride, index: 3)
    }

    /// Pixels covered by one Å at the given distance in front of the viewer.
    func pixelsPerUnit(depth: Float) -> Float {
        let scale = frame.proj.columns.1.y * viewportSize.y / 2
        return camera.perspective ? scale / max(depth, 0.1) : scale
    }

    /// Distance of a point in front of the viewer, along the viewing direction.
    func depth(of point: SIMD3<Float>) -> Float {
        let inView = frame.view * SIMD4<Float>(point, 1)
        return -inView.z
    }
}

/// A render target that is kept until its size changes.
struct Attachment {
    private var stored: MTLTexture?

    mutating func texture(_ device: MTLDevice, format: MTLPixelFormat, width: Int, height: Int,
                          sampleCount: Int, isRead: Bool = false) throws -> MTLTexture {
        if let stored, stored.width == width, stored.height == height, stored.sampleCount == sampleCount {
            return stored
        }
        let descriptor = MTLTextureDescriptor()
        descriptor.pixelFormat = format
        descriptor.width = width
        descriptor.height = height
        descriptor.storageMode = .private
        descriptor.usage = isRead ? [.renderTarget, .shaderRead] : .renderTarget
        if sampleCount > 1 {
            descriptor.textureType = .type2DMultisample
            descriptor.sampleCount = sampleCount
        }
        stored = nil   // free the old one first; both may be large
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw RenderError.makeTexture }
        stored = texture
        return texture
    }
}

extension Renderer: MTKViewDelegate {
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    /// Draws into a window. An incomplete frame is shown too, so that the view never
    /// stops reacting; `problem` says what is missing.
    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable, let commands = commandQueue.makeCommandBuffer() else { return }
        let viewport = MTLViewport(originX: 0, originY: 0,
                                   width: Double(view.drawableSize.width),
                                   height: Double(view.drawableSize.height),
                                   znear: 0, zfar: 1)
        let before = problem
        encode(to: commands, target: drawable.texture, viewport: viewport, camera: currentCamera)
        commands.present(drawable)
        picturesInFlight += 1
        commands.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async { self?.picturesInFlight -= 1 }
        }
        commands.commit()
        if let problem, problem != before { onProblem?(problem) }
    }
}
