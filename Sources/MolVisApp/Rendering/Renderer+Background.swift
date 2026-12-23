import AppKit
import Metal
import simd

/// A decoded background image, or nil when the file cannot be read. The failure is
/// remembered too, so a missing file is not looked for in every frame.
struct BackgroundImage {
    let texture: MTLTexture?
}

/// Gradient and image backgrounds. A plain color is the clear color of the frame.
extension Renderer {
    /// The background of an export replaces all of this.
    func drawBackground(_ pass: ViewPass) {
        guard clearColorOverride == nil else { return }
        let encoder = pass.encoder
        encoder.setDepthStencilState(depthStates.overlay)
        switch scene.backgroundType {
        case .solid:
            break
        case .gradient_top:
            var crop = SIMD4<Float>(0, 0, 1, 1)
            var top = ColorUtil.hexColor(scene.background) ?? .zero
            var bottom = ColorUtil.hexColor(scene.backgroundBottom) ?? .zero
            encoder.setRenderPipelineState(pass.pipelines.gradient)
            encoder.setVertexBytes(&crop, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.setFragmentBytes(&top, length: MemoryLayout<SIMD3<Float>>.stride, index: 1)
            encoder.setFragmentBytes(&bottom, length: MemoryLayout<SIMD3<Float>>.stride, index: 2)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            pass.bind(pass.frame)   // the colors took the place of the frame uniforms
        case .image:
            let image = cached(\.backgroundImage) {
                BackgroundImage(texture: scene.backgroundImagePath.flatMap(loadBackgroundImage))
            }
            guard let texture = image.texture else { break }
            var crop = Renderer.coveringCrop(image: SIMD2(Float(texture.width), Float(texture.height)),
                                             view: pass.viewportSize)
            encoder.setRenderPipelineState(pass.pipelines.image)
            encoder.setVertexBytes(&crop, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentSamplerState(sampler, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.setDepthStencilState(depthStates.solid)
    }

    /// The centered part of an image that fills the view without distortion, as
    /// left, top, right and bottom edge in fractions of the image.
    private static func coveringCrop(image: SIMD2<Float>, view: SIMD2<Float>) -> SIMD4<Float> {
        let imageAspect = image.x / image.y
        let viewAspect = view.y > 0 ? view.x / view.y : 1
        let share = SIMD2(min(viewAspect / imageAspect, 1), min(imageAspect / viewAspect, 1))
        let low = (SIMD2<Float>(repeating: 1) - share) / 2
        return SIMD4(low.x, low.y, low.x + share.x, low.y + share.y)
    }

    // MARK: Files

    /// Largest width or height of a decoded background image. Photos beyond it would
    /// take hundreds of MB and may exceed what the GPU accepts.
    static let backgroundMaxDimension = 4096

    /// `image` scaled down to at most `maxDimension` pixels per side, unchanged when
    /// it is smaller, or nil when it cannot be drawn.
    static func cappedBackgroundImage(_ image: CGImage, maxDimension: Int) -> CGImage? {
        guard image.width > 0, image.height > 0, maxDimension > 0 else { return nil }
        let largest = max(image.width, image.height)
        guard largest > maxDimension else { return image }
        let scale = CGFloat(maxDimension) / CGFloat(largest)
        let width = max(1, Int(CGFloat(image.width) * scale))
        let height = max(1, Int(CGFloat(image.height) * scale))
        return drawPixels(of: image, width: width, height: height) { context, _ in context.makeImage() }
    }

    private func loadBackgroundImage(path: String) -> MTLTexture? {
        guard !path.isEmpty, let file = NSImage(contentsOfFile: path),
              let image = file.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let capped = Renderer.cappedBackgroundImage(image, maxDimension: Renderer.backgroundMaxDimension)
        else { return nil }
        return Renderer.drawPixels(of: capped, width: capped.width, height: capped.height) { _, pixels in
            try? makeTexture(pixels, width: capped.width, height: capped.height)
        }
    }

    /// Draws `image` at the given size and passes on the context and its RGBA pixels.
    private static func drawPixels<Output>(of image: CGImage, width: Int, height: Int,
                                           _ use: (CGContext, [UInt8]) -> Output?) -> Output? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let bytes = UnsafeRawBufferPointer(start: data, count: width * height * 4)
        return use(context, Array(bytes))
    }
}
