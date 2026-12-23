import Metal
import simd

/// Stereo pictures for colored glasses.
extension Renderer {
    /// Angle between the two views in degrees.
    private static let stereoAngle: Float = 3

    /// Draws the scene for each eye and merges the views by color channel.
    func encodeAnaglyph(to commandBuffer: MTLCommandBuffer, target: MTLTexture,
                        viewport: MTLViewport, camera: Camera) throws {
        let angles = [-Renderer.stereoAngle / 2, Renderer.stereoAngle / 2]
        var views: [MTLTexture] = []
        for (index, angle) in angles.enumerated() {
            let view = try eyeAttachments[index].texture(device, format: RenderPipelines.colorFormat,
                                                         width: target.width, height: target.height,
                                                         sampleCount: 1, isRead: true)
            try encodeView(to: commandBuffer, target: view, viewport: viewport,
                           camera: Renderer.eyeCamera(camera, angle: angle))
            views.append(view)
        }
        try merge(views, into: target, viewport: viewport, commandBuffer)
    }

    /// The camera moved around the structure by `angle` degrees to the right. Unlike
    /// a sideways shift this also gives depth in an orthographic view.
    static func eyeCamera(_ camera: Camera, angle: Float) -> Camera {
        var eye = camera
        let turn = simd_quatf(angle: angle * .pi / 180, axis: SIMD3(0, 1, 0))
        eye.rotation = camera.rotation * turn
        return eye
    }

    private func merge(_ views: [MTLTexture], into target: MTLTexture, viewport: MTLViewport,
                       _ commandBuffer: MTLCommandBuffer) throws {
        let pipeline = try RenderPipelines.merge(device: device)
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            throw RenderError.makeEncoder
        }
        defer { encoder.endEncoding() }
        let masks = AnaglyphChannelMasks.forMode(scene.anaglyphMode)
        var crop = SIMD4<Float>(0, 0, 1, 1)
        var left = masks.left, right = masks.right
        encoder.setViewport(viewport)
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&crop, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setFragmentTextures(views, range: 0..<views.count)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.setFragmentBytes(&left, length: MemoryLayout<SIMD3<Float>>.stride, index: 1)
        encoder.setFragmentBytes(&right, length: MemoryLayout<SIMD3<Float>>.stride, index: 2)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
}
