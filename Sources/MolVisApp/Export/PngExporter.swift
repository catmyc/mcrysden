import AppKit
import Metal
import MetalKit
import simd

enum PngExportError: Error { case noGPU, noTex, noCGImage, noPNG, noCommandBuffer, encodeFailed, commandBufferError(Error) }

struct RenderExportOptions {
    var labels: [LabelOverlayView.Label] = []
    var showBZLandmarks = false
    var coordinationNumbers: [Int] = []
    var showCoordinationColors: Bool = false
    var selectedKPathNode: Int? = nil
    var msaaSampleCount: Int? = nil
    /// Runtime-only comparison displacement arrows. Populated only for the
    /// visible Metal canvas; headless/vector defaults remain empty so the
    /// unused path is unchanged.
    var displacementArrows: [(start: SIMD3<Float>, vector: SIMD3<Float>)] = []
    var showDisplacementArrows: Bool = false
    /// How much larger the image is than the view it shows. The labels are placed in points of
    /// that view; text and lines grow with the image.
    var scale: CGFloat = 1
}

enum PngExporter {
    /// Largest number of pixels of an image, for all formats.
    private static let maxPixels = 16_000_000

    /// Checks the size before anything is allocated, and before the conversion to whole numbers,
    /// which would stop the app for sizes that are too large.
    static func pixelSize(_ size: CGSize) throws -> (width: Int, height: Int) {
        let width = size.width.rounded(), height = size.height.rounded()
        let allowed = 1...RasterExporter.maxAxisDimension
        guard allowed.contains(width), allowed.contains(height),
              Int(width) * Int(height) <= maxPixels else { throw PngExportError.noTex }
        return (Int(width), Int(height))
    }

    static func render(scene: Scene, camera: Camera?, size: CGSize,
                       background: NSColor? = nil, transparent: Bool = false) throws -> CGImage {
        var renderer: Renderer?
        return try render(scene: scene, camera: camera, size: size, background: background,
                          transparent: transparent, reusing: &renderer)
    }

    /// Like `render(scene:camera:size:)`, but leaves the renderer in `shared` for the next image.
    /// Setting up a renderer takes longer than drawing one frame of an animation.
    static func render(scene: Scene, camera: Camera?, size: CGSize,
                       background: NSColor? = nil, transparent: Bool = false,
                       reusing shared: inout Renderer?) throws -> CGImage {
        try draw(scene, camera: camera, size: size, options: RenderExportOptions(),
                 clearColor: transparent ? MTLClearColorMake(0, 0, 0, 0) : background.map(clearColor),
                 reusing: &shared)
    }

    /// Render the scene to PNG at `size`. Returns the rendered CGImage so a caller can
    /// validate pixel content (used by the export tests) in addition to the written file.
    @discardableResult
    static func export(scene: Scene, camera: Camera?, to url: URL, size: CGSize,
                       options: RenderExportOptions = RenderExportOptions(),
                       background: NSColor? = nil, transparent: Bool = false) throws -> CGImage {
        let color = transparent ? MTLClearColorMake(0, 0, 0, 0) : background.map(clearColor)
        let image = try picture(of: scene, camera: camera, size: size, options: options, clearColor: color)
        try write(cgImage: image, to: url)
        return image
    }

    /// The scene with its labels.
    static func picture(of scene: Scene, camera: Camera?, size: CGSize, options: RenderExportOptions,
                        clearColor: MTLClearColor? = nil) throws -> CGImage {
        var renderer: Renderer?
        let drawing = try draw(scene, camera: camera, size: size, options: options, clearColor: clearColor,
                               reusing: &renderer)
        return try composite(labels: options.labels, onto: drawing, scale: options.scale)
    }

    /// Draws the scene without its labels, through the same render path as the window. All image
    /// formats, the thumbnails and the animations start from here.
    ///
    /// `clearColor` replaces the background of the scene, also a gradient or a picture. Without a
    /// camera the scene is framed like a file that was just opened. `recorder` receives the lines.
    static func draw(_ scene: Scene, camera: Camera?, size: CGSize, options: RenderExportOptions,
                     clearColor: MTLClearColor?, recorder: LineRecorder? = nil,
                     reusing shared: inout Renderer?) throws -> CGImage {
        let (width, height) = try pixelSize(size)
        if shared == nil {
            guard let device = MTLCreateSystemDefaultDevice() else { throw PngExportError.noGPU }
            shared = try Renderer(device: device)
        }
        guard let renderer = shared else { throw PngExportError.noGPU }
        var scene = scene
        scene.lineWidth *= Float(max(1, options.scale))
        renderer.scene = scene
        renderer.showBZLandmarks = options.showBZLandmarks
        renderer.coordinationNumbers = options.coordinationNumbers
        renderer.showCoordinationColors = options.showCoordinationColors
        renderer.selectedKPathNode = options.selectedKPathNode
        renderer.msaaSampleCount = options.msaaSampleCount ?? scene.msaaSampleCount
        renderer.displacementArrows = options.displacementArrows
        renderer.showDisplacementArrows = options.showDisplacementArrows
        renderer.clearColorOverride = clearColor
        renderer.lineRecorder = recorder
        defer { (renderer.clearColorOverride, renderer.lineRecorder) = (nil, nil) }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = renderer.device.makeTexture(descriptor: descriptor) else { throw PngExportError.noTex }
        guard let commands = renderer.commandQueue.makeCommandBuffer() else { throw PngExportError.noCommandBuffer }
        var view = camera ?? scene.defaultCamera()
        // A camera from an old file may have no direction at all.
        if view.rotation.length == 0 { view.rotation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        let viewport = MTLViewport(originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1)
        let isComplete = renderer.encode(to: commands, target: texture, viewport: viewport, camera: view)
        commands.commit()
        commands.waitUntilCompleted()
        // Report a failure instead of writing an image that is empty or incomplete.
        guard isComplete else { throw PngExportError.encodeFailed }
        if let error = commands.error { throw PngExportError.commandBufferError(error) }
        return try image(of: texture)
    }

    /// Copies the pixels of an RGBA texture.
    private static func image(of texture: MTLTexture) throws -> CGImage {
        let (width, height) = (texture.width, texture.height)
        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format),
              let pixels = context.data else { throw PngExportError.noCGImage }
        texture.getBytes(pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let image = context.makeImage() else { throw PngExportError.noCGImage }
        return image
    }

    /// Write an already-rendered AppKit graph through the same PNG encoder used
    /// by Metal scenes.
    static func write(cgImage: CGImage, to url: URL) throws {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw PngExportError.noPNG }
        try png.write(to: url, options: .atomic)
    }

    /// Draws labels onto an image that is `scale` times as large as the view they were placed for.
    static func composite(labels: [LabelOverlayView.Label], onto image: CGImage,
                          scale: CGFloat = 1) throws -> CGImage {
        let exportableLabels = labels.filter(\.isExportable)
        guard !exportableLabels.isEmpty else { return image }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { throw PngExportError.noCGImage }
        NSGraphicsContext.saveGraphicsState()
        LabelOverlayView.draw(exportableLabels, in: context.cgContext,
                              size: CGSize(width: image.width, height: image.height), scale: scale)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        guard let composited = rep.cgImage else { throw PngExportError.noCGImage }
        return composited
    }

    static func clearColor(_ hex: String) -> MTLClearColor {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return MTLClearColorMake(0,0,0,1) }
        return MTLClearColorMake(Double((v >> 16) & 0xFF) / 255.0,
                                 Double((v >> 8) & 0xFF) / 255.0,
                                 Double(v & 0xFF) / 255.0, 1)
    }

    static func clearColor(_ color: NSColor) -> MTLClearColor {
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        return MTLClearColorMake(Double(rgb.redComponent), Double(rgb.greenComponent),
                                 Double(rgb.blueComponent), Double(rgb.alphaComponent))
    }
}
