import AppKit
import Metal
import MetalKit
import simd

/// Solid, gradient and image backgrounds.
extension Renderer {
    // MARK: - Background image rendering

    /// Load (or return the cached) background image texture. Lazily loads from
    /// scene.backgroundImagePath; returns nil on any failure (missing file,
    /// corrupt image, zero size) so the renderer falls back to solid/gradient.
    /// Cached per (path, device); invalidated when the path or device changes.
    func currentBackgroundImageTexture() -> MTLTexture? {
        let path = scene.backgroundImagePath
        guard let path, !path.isEmpty else {
            // Path nil/empty: clear any stale cache.
            cachedBgImageTexture = nil
            cachedBgImagePath = nil
            return nil
        }
        if cachedBgImagePath == path, cachedBgImageDevice === device, let tex = cachedBgImageTexture {
            return tex
        }
        // Path changed or first load: attempt to load.
        guard let tex = Renderer.loadBackgroundImage(path: path, device: device) else {
            cachedBgImageTexture = nil
            cachedBgImagePath = nil
            return nil
        }
        cachedBgImageTexture = tex
        cachedBgImagePath = path
        cachedBgImageDevice = device
        return tex
    }

    /// Maximum decoded background image dimension (px). Caps memory use
    /// (RGBA8 = w*h*4 bytes) and keeps the texture within Metal's size limits;
    /// a large photo can otherwise allocate hundreds of MB.
    static let backgroundMaxDimension = 4096

    /// Return a CGImage whose largest dimension is at most `maxDimension`,
    /// downsampled aspect-preserving when either original dimension exceeds the
    /// cap (the largest dimension becomes exactly maxDimension), returned unchanged
    /// when within the cap, or nil on any failure.
    static func cappedBackgroundImage(_ cgImage: CGImage, maxDimension: Int) -> CGImage? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0, maxDimension > 0 else { return nil }
        if max(w, h) <= maxDimension {
            return cgImage
        }
        let scale = CGFloat(maxDimension) / CGFloat(max(w, h))
        let newW = max(1, Int(CGFloat(w) * scale))
        let newH = max(1, Int(CGFloat(h) * scale))
        let bytesPerRow = newW * 4
        var pixels = [UInt8](repeating: 0, count: newH * bytesPerRow)
        guard let context = CGContext(data: &pixels, width: newW, height: newH,
                                      bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return context.makeImage()
    }

    /// Load an image file into an MTLPixelFormat .rgba8Unorm texture. Returns
    /// nil on any failure (file missing, unreadable, zero dimensions, decode
    /// error). Never throws — the renderer must never crash on a bad image.
    static func loadBackgroundImage(path: String, device: MTLDevice) -> MTLTexture? {
        let url = URL(fileURLWithPath: path)
        if let dataProvider = CGDataProvider(filename: url.path),
           let cg = CGImage(pngDataProviderSource: dataProvider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
                ?? CGImage(jpegDataProviderSource: dataProvider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
           let capped = Renderer.cappedBackgroundImage(cg, maxDimension: Renderer.backgroundMaxDimension) {
            return cgImageToTexture(capped, device: device)
        }
        // Fallback for other formats (tiff, bmp, etc.).
        if let nsImage = NSImage(contentsOf: url), let cg = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let capped = Renderer.cappedBackgroundImage(cg, maxDimension: Renderer.backgroundMaxDimension) {
            return cgImageToTexture(capped, device: device)
        }
        return nil
    }

    /// Convert a CGImage to an RGBA8 MTLTexture. Returns nil on failure.
    static func cgImageToTexture(_ cgImage: CGImage, device: MTLDevice) -> MTLTexture? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }
        let bytesPerRow = width * 4
        // Belt-and-braces: width is capped at backgroundMaxDimension (4096),
        // so this product cannot overflow, but guard the allocation count anyway.
        guard bytesPerRow > 0, height > 0, bytesPerRow <= Int.max / height else { return nil }
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        guard let context = CGContext(data: &pixels, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let desc = MTLTextureDescriptor()
        desc.pixelFormat = .rgba8Unorm
        desc.width = width
        desc.height = height
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                    withBytes: pixels, bytesPerRow: bytesPerRow)
        return tex
    }

    /// Draw the background image as a fullscreen scale-to-cover quad FIRST
    /// (before all other geometry, no depth write). Uses the screen-space
    /// bgImage pipeline. The uv mapping implements scale-to-cover: the image
    /// fills the frame, cropping overflow, centered.
    func drawBackgroundImage(_ enc: MTLRenderCommandEncoder, texture: MTLTexture, w: Int, h: Int) {
        enc.setDepthStencilState(overlayDepthState)          // always-pass, never-write
        enc.setRenderPipelineState(bgImagePipeline)
        // Scale-to-cover uv mapping: compute the crop so the image fills the
        // viewport, centered, cropping the overflow.
        let imgAspect = Float(texture.width) / Float(texture.height)
        let viewAspect = (h > 0) ? Float(w) / Float(h) : 1.0
        var u0: Float = 0, v0: Float = 0, u1: Float = 1, v1: Float = 1
        if imgAspect > viewAspect {
            // Image wider than view: crop left/right.
            let crop = viewAspect / imgAspect
            u0 = (1.0 - crop) * 0.5
            u1 = u0 + crop
        } else {
            // Image taller than view: crop top/bottom.
            let crop = imgAspect / viewAspect
            v0 = (1.0 - crop) * 0.5
            v1 = v0 + crop
        }
        struct V { var pos: SIMD2<Float>; var uv: SIMD2<Float> }
        let key = (imgW: texture.width, imgH: texture.height, viewW: w, viewH: h)
        if cachedBgQuadKey != key || cachedBgQuadBuffer == nil {
            let newVerts: [V] = [
                V(pos: SIMD2(-1, -1), uv: SIMD2(u0, v1)),
                V(pos: SIMD2( 1, -1), uv: SIMD2(u1, v1)),
                V(pos: SIMD2(-1,  1), uv: SIMD2(u0, v0)),
                V(pos: SIMD2(-1,  1), uv: SIMD2(u0, v0)),
                V(pos: SIMD2( 1, -1), uv: SIMD2(u1, v1)),
                V(pos: SIMD2( 1,  1), uv: SIMD2(u1, v0)),
            ]
            if let buf = device.makeBuffer(bytes: newVerts, length: newVerts.count * MemoryLayout<V>.stride, options: []) {
                cachedBgQuadBuffer = buf
                cachedBgQuadKey = key
            } else {
                return
            }
        }
        guard let vb = cachedBgQuadBuffer else { return }
        enc.setVertexBuffer(vb, offset: 0, index: 0)
        enc.setFragmentTexture(texture, index: 0)
        enc.setFragmentSamplerState(texQuadSampler, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        enc.setDepthStencilState(depthStencilState)           // restore for the scene
    }

    /// Draw the vertical-gradient backdrop quad (called only when backgroundType
    /// == .gradient_top). Held at NDC z = 1.0 (far) with the overlay depth state
    /// (always-pass, never-write) so it never occludes the scene; the scene draw
    /// resets the depth state to .less afterwards.
    @discardableResult
    func drawGradient(_ enc: MTLRenderCommandEncoder) -> Bool {
        enc.setDepthStencilState(overlayDepthState)          // always-pass, never-write
        enc.setRenderPipelineState(gradPipeline)
        enc.setVertexBuffer(quadVB, offset: 0, index: 0)
        var top = Renderer.float3FromHex(scene.background)
        var bottom = Renderer.float3FromHex(scene.backgroundBottom)
        enc.setFragmentBytes(&top, length: MemoryLayout<SIMD3<Float>>.stride, index: 1)
        enc.setFragmentBytes(&bottom, length: MemoryLayout<SIMD3<Float>>.stride, index: 2)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        enc.setDepthStencilState(depthStencilState)           // restore for the scene
        return true
    }
}
