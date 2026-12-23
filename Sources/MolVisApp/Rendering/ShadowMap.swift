import Metal
import simd

/// How far the light of one lamp gets: the distances of the nearest solids, seen from the lamp.
struct ShadowMap {
    let texture: MTLTexture
    /// Turns a point in space into its place on the map and its distance, all from 0 to 1.
    let matrix: float4x4
    /// Width of a map pixel in Å.
    let pixelWidth: Float
}

extension Renderer {
    /// Shadows fade out over about three times this width in Å, which hides the map's pixels.
    private static let shadowPixelWidth: Float = 0.05
    private static let shadowMapSizes: ClosedRange<Float> = 128...2048

    /// Draws the structure as seen from `light`. There is no map while shadows are off, and
    /// none for a see-through structure, which lets the light pass.
    func makeShadowMap(_ commands: MTLCommandBuffer, light: DirectedLight?) throws -> ShadowMap? {
        guard let light, scene.shadowStrength > 0, scene.opacity >= 1, scene.showStructure, !scene.displayMode.is2D,
              let bounds = try structureBuffers().bounds else { return nil }
        let sizes = Renderer.shadowMapSizes
        let wanted = (2 * bounds.radius / Renderer.shadowPixelWidth).rounded(.up)
        let size = min(max(wanted, sizes.lowerBound), sizes.upperBound)

        let descriptor = MTLRenderPassDescriptor()
        let depth = descriptor.depthAttachment!
        depth.texture = try shadowAttachment.texture(device, format: RenderPipelines.depthFormat, width: Int(size),
                                                     height: Int(size), sampleCount: 1, isRead: true)
        depth.loadAction = .clear
        depth.clearDepth = 1
        depth.storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor), let texture = depth.texture else {
            throw RenderError.makeEncoder
        }
        defer { encoder.endEncoding() }

        let view = Renderer.viewMatrix(from: light.direction, center: bounds.center)
        let radius = bounds.radius
        let proj = float4x4(orthographicLeft: -radius, right: radius, bottom: -radius, top: radius,
                            near: -radius, far: radius)
        let viewport = MTLViewport(originX: 0, originY: 0, width: Double(size), height: Double(size), znear: 0, zfar: 1)
        let pipelines = try RenderPipelines.shared(device: device, sampleCount: 1, purpose: .shadow)
        let pass = ViewPass(encoder: encoder, pipelines: pipelines, sampleCount: 1, viewport: viewport,
                            camera: Camera(), frame: Renderer.makeFrame(view: view, proj: proj, lighting: scene.lighting,
                                                                        eye: bounds.center + light.direction * radius))
        encoder.setViewport(viewport)
        encoder.setDepthStencilState(depthStates.solid)
        pass.bind(pass.frame)
        try drawStructure(pass)

        // From clip space (-1...1, upwards) to the texture (0...1, downwards).
        var toTexture = matrix_identity_float4x4
        toTexture.columns.0.x = 0.5
        toTexture.columns.1.y = -0.5
        toTexture.columns.3 = SIMD4(0.5, 0.5, 0, 1)
        return ShadowMap(texture: texture, matrix: toTexture * proj * view, pixelWidth: 2 * radius / size)
    }

    /// Looks at `center` from the given direction, with any side up.
    private static func viewMatrix(from direction: SIMD3<Float>, center: SIMD3<Float>) -> float4x4 {
        let reference = abs(direction.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)
        let side = simd_normalize(simd_cross(reference, direction))
        let up = simd_cross(direction, side)
        let turn = float4x4(SIMD4(side, 0), SIMD4(up, 0), SIMD4(direction, 0), SIMD4(0, 0, 0, 1))
        return turn.transpose * float4x4(translation: -center)
    }
}
