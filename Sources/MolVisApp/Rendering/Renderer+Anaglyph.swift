import AppKit
import Metal
import MetalKit
import simd

/// Red/cyan and other anaglyph stereo modes.
extension Renderer {
    // MARK: - Anaglyph stereo rendering

    /// Deterministic eye separation for anaglyph rendering: a fixed fraction of
    /// the scene's bounding-sphere radius, clamped to a sane range. Returns 0
    /// for an empty scene (caller falls back to single-view render).
    func anaglyphEyeSeparation() -> Float {
        let r = scene.boundingSphereRadius()
        guard r > 1e-6 else { return 0 }
        let sep = r * 0.03
        return min(5.0, max(0.5, sep))
    }

    /// The camera's lateral (right) axis in world space. The view matrix is
    /// R^T * translate(-eye), so the camera's right direction is the first
    /// column of the rotation matrix R.
    func cameraRightAxis(_ cam: Camera) -> SIMD3<Float> {
        let r = float4x4(cam.rotation)
        return SIMD3<Float>(r[0][0], r[1][0], r[2][0])
    }

    /// Build an eye camera by shifting the orbit center along the camera's
    /// lateral axis. Shifting the center (not just the eye) produces the
    /// parallax effect while keeping the orbit target consistent.
    func anaglyphEyeCamera(_ cam: Camera, offset: Float) -> Camera {
        var eye = cam
        let right = cameraRightAxis(cam)
        eye.center = cam.center + right * offset
        return eye
    }

    /// Render one anaglyph eye into the given single-sample target texture.
    /// Handles both the single-sample and MSAA-resolve paths transparently.
    func renderAnaglyphEye(to target: MTLTexture, commandBuffer: MTLCommandBuffer,
                                   viewport: MTLViewport, cam: Camera,
                                   w: Int, h: Int, clearColor: MTLClearColor,
                                   sampleCount: Int) -> Bool {
        // Build the per-eye frame buffer.
        let aspect = h > 0 ? Float(w) / Float(h) : 1.0
        let bgColor: SIMD3<Float>
        if let override = clearColorOverride {
            bgColor = SIMD3<Float>(Float(override.red), Float(override.green), Float(override.blue))
        } else if scene.backgroundType == .gradient_top {
            bgColor = Renderer.float3FromHex(scene.backgroundBottom)
        } else {
            bgColor = Renderer.float3FromHex(scene.background)
        }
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
        if let light = multiLightDir(view: cam.viewMatrix()) {
            frame.lightDir = light.dir
            frame.diffuse = min(scene.lighting.diffuse * light.intensity, 1.0)
        }
        guard let frameBuffer = device.makeBuffer(bytes: &frame, length: MemoryLayout<FrameData>.stride, options: []) else { return false }

        if sampleCount > 1 {
            return renderAnaglyphEyeMSAA(to: target, commandBuffer: commandBuffer,
                                          viewport: viewport, cam: cam,
                                          frameBuffer: frameBuffer, w: w, h: h,
                                          clearColor: clearColor, sampleCount: sampleCount)
        }

        guard ensureDepthTexture(width: w, height: h) else { return false }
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
        guard let depthStencilState else { enc.endEncoding(); return false }
        enc.setDepthStencilState(depthStencilState)
        // Draw the background image (if any) into the eye texture too, so the
        // merge step composites a consistent backdrop for both eyes.
        if scene.backgroundType == .image && clearColorOverride == nil,
           let tex = currentBackgroundImageTexture() {
            drawBackgroundImage(enc, texture: tex, w: w, h: h)
        }
        guard drawScene(enc: enc, frameBuffer: frameBuffer, w: w, h: h, cam: cam) else { enc.endEncoding(); return false }
        enc.endEncoding()
        return true
    }

    /// MSAA variant of the anaglyph eye render: render into a multisample
    /// texture and resolve into the single-sample eye target.
    func renderAnaglyphEyeMSAA(to target: MTLTexture, commandBuffer: MTLCommandBuffer,
                                        viewport: MTLViewport, cam: Camera,
                                        frameBuffer: MTLBuffer, w: Int, h: Int,
                                        clearColor: MTLClearColor, sampleCount: Int) -> Bool {
        guard makeMSAAPipelines(sampleCount: sampleCount) else { return false }
        let pipelines = msaaPipelineCache[sampleCount]!
        guard let msaaColor = ensureMSAAColorTexture(width: w, height: h, sampleCount: sampleCount) else { return false }
        guard let msaaDepth = ensureMSAADepthTexture(width: w, height: h, sampleCount: sampleCount) else { return false }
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
        if scene.backgroundType == .image && clearColorOverride == nil,
           let tex = currentBackgroundImageTexture() {
            drawBackgroundImage(enc, texture: tex, w: w, h: h)
        }
        guard drawScene(enc: enc, frameBuffer: frameBuffer, w: w, h: h, cam: cam) else { enc.endEncoding(); return false }
        enc.endEncoding()
        return true
    }

    /// Ensure the intermediate single-sample anaglyph eye textures exist and
    /// match the target size. Recreated when dimensions change.
    func ensureEyeTextures(w: Int, h: Int) -> Bool {
        if eyeTextureSize.w == w, eyeTextureSize.h == h,
           leftEyeTexture != nil, rightEyeTexture != nil { return true }
        let desc = MTLTextureDescriptor()
        desc.pixelFormat = .rgba8Unorm
        desc.width = w
        desc.height = h
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let left = device.makeTexture(descriptor: desc),
              let right = device.makeTexture(descriptor: desc) else { return false }
        leftEyeTexture = left
        rightEyeTexture = right
        eyeTextureSize = (w, h)
        return true
    }

    /// Top-level anaglyph encode: render both eyes, then merge into the target.
    @discardableResult
    func encodeAnaglyph(to commandBuffer: MTLCommandBuffer, target: MTLTexture,
                                viewport: MTLViewport, cam: Camera,
                                w: Int, h: Int, effectiveCount: Int) -> Bool {
        // Fall back to single-view render if the scene is empty, the camera is
        // invalid, or the geometry is degenerate (no meaningful parallax).
        let sep = anaglyphEyeSeparation()
        guard sep > 0, !scene.atoms.isEmpty else {
            // Re-enter the normal single-view path with the original camera.
            // Build a minimal frame and reuse the single-sample/MSAA path by
            // temporarily disabling anaglyph.
            let saved = scene.anaglyphMode
            scene.anaglyphMode = .off
            defer { scene.anaglyphMode = saved }
            return encodeAnaglyphFallback(to: commandBuffer, target: target, viewport: viewport,
                                          cam: cam, w: w, h: h, effectiveCount: effectiveCount)
        }

        guard ensureEyeTextures(w: w, h: h) else { return false }

        let clearColor: MTLClearColor
        if let override = clearColorOverride {
            clearColor = override
        } else {
            clearColor = scene.backgroundType == .gradient_top
                ? Renderer.MTLClearColorFromString(scene.backgroundBottom)
                : Renderer.MTLClearColorFromString(scene.background)
        }

        let leftCam = anaglyphEyeCamera(cam, offset: -sep / 2)
        let rightCam = anaglyphEyeCamera(cam, offset: sep / 2)

        guard let leftTarget = leftEyeTexture, let rightTarget = rightEyeTexture else { return false }
        guard renderAnaglyphEye(to: leftTarget, commandBuffer: commandBuffer,
                                viewport: viewport, cam: leftCam,
                                w: w, h: h, clearColor: clearColor,
                                sampleCount: effectiveCount) else { return false }
        guard renderAnaglyphEye(to: rightTarget, commandBuffer: commandBuffer,
                                viewport: viewport, cam: rightCam,
                                w: w, h: h, clearColor: clearColor,
                                sampleCount: effectiveCount) else { return false }

        return mergeAnaglyph(to: target, commandBuffer: commandBuffer,
                             viewport: viewport, w: w, h: h)
    }

    /// Fallback single-view render for anaglyph when the scene is empty or
    /// geometry is degenerate. Re-runs the normal encode path with anaglyph
    /// temporarily disabled.
    func encodeAnaglyphFallback(to commandBuffer: MTLCommandBuffer, target: MTLTexture,
                                        viewport: MTLViewport, cam: Camera,
                                        w: Int, h: Int, effectiveCount: Int) -> Bool {
        let aspect = h > 0 ? Float(w) / Float(h) : 1.0
        let bgColor: SIMD3<Float>
        if let override = clearColorOverride {
            bgColor = SIMD3<Float>(Float(override.red), Float(override.green), Float(override.blue))
        } else if scene.backgroundType == .gradient_top {
            bgColor = Renderer.float3FromHex(scene.backgroundBottom)
        } else {
            bgColor = Renderer.float3FromHex(scene.background)
        }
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
        if let light = multiLightDir(view: cam.viewMatrix()) {
            frame.lightDir = light.dir
            frame.diffuse = min(scene.lighting.diffuse * light.intensity, 1.0)
        }
        guard let frameBuffer = device.makeBuffer(bytes: &frame, length: MemoryLayout<FrameData>.stride, options: []) else { return false }
        if effectiveCount > 1 {
            return encodeMSAA(to: commandBuffer, target: target, viewport: viewport,
                              cam: cam, frameBuffer: frameBuffer, w: w, h: h,
                              sampleCount: effectiveCount)
        }
        guard ensureDepthTexture(width: w, height: h) else { return false }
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
        guard let depthStencilState else { enc.endEncoding(); return false }
        enc.setDepthStencilState(depthStencilState)
        guard drawScene(enc: enc, frameBuffer: frameBuffer, w: w, h: h, cam: cam) else { enc.endEncoding(); return false }
        enc.endEncoding()
        return true
    }

    /// Merge the two anaglyph eye textures into the final target using the
    /// per-channel masks for the current anaglyph mode.
    func mergeAnaglyph(to target: MTLTexture, commandBuffer: MTLCommandBuffer,
                               viewport: MTLViewport, w: Int, h: Int) -> Bool {
        guard let left = leftEyeTexture, let right = rightEyeTexture else { return false }
        let masks = AnaglyphChannelMasks.forMode(scene.anaglyphMode)
        let desc = MTLRenderPassDescriptor()
        desc.colorAttachments[0].texture = target
        desc.colorAttachments[0].loadAction = .dontCare
        desc.colorAttachments[0].storeAction = .store
        guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: desc) else { return false }
        enc.setViewport(viewport)
        enc.setRenderPipelineState(mergePipeline)
        enc.setVertexBuffer(bgQuadVB, offset: 0, index: 0)
        enc.setFragmentTexture(left, index: 0)
        enc.setFragmentTexture(right, index: 1)
        enc.setFragmentSamplerState(texQuadSampler, index: 0)
        var leftMask = SIMD4<Float>(masks.left.x, masks.left.y, masks.left.z, 0)
        var rightMask = SIMD4<Float>(masks.right.x, masks.right.y, masks.right.z, 0)
        enc.setFragmentBytes(&leftMask, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
        enc.setFragmentBytes(&rightMask, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        enc.endEncoding()
        return true
    }
}
