import AppKit
import SwiftUI
import UniformTypeIdentifiers
import simd

/// Headless and GUI image export dispatch.
extension App {
    /// Graphs and label overlays are defined in AppKit points, so GUI export uses
    /// the viewport's logical size. Higher-resolution output belongs to the future
    /// configurable-dimensions workflow rather than silently changing typography.
    static func exportSizeForViewport(_ viewportSize: CGSize) -> CGSize { viewportSize }

    /// Build an NSColor from a clear-color tuple. Returns nil for transparent (alpha 0).
    static func color(from clearColor: (r: Double, g: Double, b: Double, a: Double)?) -> NSColor? {
        guard let c = clearColor, c.a > 0 else { return nil }
        return NSColor(deviceRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }

    static func validateExportDestination(_ output: URL, input: URL, state: URL?) throws {
        // Pairwise: no two of {input, state, output} may alias one another
        // (canonical path, symlink target, or hardlink inode) — exporting onto
        // an input/state would corrupt the source, and an input that is the same
        // file as its state is a malformed invocation.
        if let state, sameFile(input, state) {
            throw CLIError.invalid("input and state alias the same file: \(input.path)")
        }
        for protected in [input, state].compactMap({ $0 }) where sameFile(output, protected) {
            throw CLIError.invalid("export output aliases protected input: \(protected.path)")
        }
    }

    /// GUI writes must not replace the file currently supplying the live scene.
    /// `sameFile` covers equal paths, symlinks, and existing hardlink aliases.
    static func validateGUIWriteDestination(_ output: URL, source: URL?) throws {
        guard let source, sameFile(output, source) else { return }
        throw CLIError.invalid("destination aliases loaded source: \(source.path)")
    }

    static func sameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        let left = lhs.standardizedFileURL.resolvingSymlinksInPath()
        let right = rhs.standardizedFileURL.resolvingSymlinksInPath()
        if left.path == right.path { return true }
        let fm = FileManager.default
        guard let la = try? fm.attributesOfItem(atPath: left.path),
              let ra = try? fm.attributesOfItem(atPath: right.path),
              let lfs = la[.systemNumber] as? NSNumber,
              let rfs = ra[.systemNumber] as? NSNumber,
              let lfile = la[.systemFileNumber] as? NSNumber,
              let rfile = ra[.systemFileNumber] as? NSNumber else { return false }
        return lfs == rfs && lfile == rfile
    }

    /// - Parameters:
    ///   - energies: The energies that band structures and densities of states show.
    ///   - drawsPlaneInScene: Draws a colour plane where it lies in the structure, as the window
    ///     does, instead of a plot of the plane alone.
    @MainActor
    @discardableResult
    static func exportScene(_ scene: Scene, camera: Camera?, to url: URL, size: CGSize,
                            options: RenderExportOptions = RenderExportOptions(),
                            exportOptions: ExportOptions? = nil, energies: PlotEnergies = PlotEnergies(),
                            drawsPlaneInScene: Bool = false) throws -> CGImage {
        // Compute the effective clear color: explicit export option wins, else derive
        // from the scene background so callers without options preserve gradients.
        // Only pass an explicit background override when export options were
        // supplied. Otherwise leave it nil so the scene's own background
        // (including gradients) is preserved for CLI/headless/clipboard exports.
        let effectiveBackground: (r: Double, g: Double, b: Double, a: Double)? =
            exportOptions?.clearColor
        guard supportedExportExtensions.contains(url.pathExtension.lowercased()) else {
            throw CLIError.invalid("unsupported export extension: \(url.pathExtension)")
        }
        // Route size through the shared validator so the DOS/band/plane graph routes
        // below never trap on an Int cast or allocate an absurd buffer; any
        // non-finite/non-positive/oversized/overflowing size throws here first.
        let _ = try validatedExportSize(size)
        // Graph/color-plane exports: EPS/PS have no alpha support.
        if exportOptions?.isTransparent == true && ["eps", "ps"].contains(url.pathExtension.lowercased()) {
            throw CLIError.invalid("transparent export is not supported for \(url.pathExtension.uppercased()); use PNG or PDF instead")
        }
        let isTransparent = exportOptions?.isTransparent ?? false
        // A plot is white until the user picks a background. The standard one is meant for structures.
        let graphBackground = exportOptions?.hasStandardBackground == true ? nil : Self.color(from: effectiveBackground)
        // Derive effective render options so the export panel's MSAA picker actually
        // reaches the renderer. An explicit exportOptions.msaaSampleCount override
        // (including 1 = force Off) wins; when nil (Use Document) we preserve the
        // incoming options.msaaSampleCount so the scene's own value — or a CLI
        // --msaa override already baked into options — still applies. Without this,
        // the export panel's MSAA selection is silently dropped on the render path.
        var effectiveOptions = options
        if let msaa = exportOptions?.msaaSampleCount {
            effectiveOptions.msaaSampleCount = msaa
        }
        if scene.showBandSurface, let surface = scene.bandSurface {
            return try exportGraph(BandSurfaceView(frame: NSRect(origin: .zero, size: size)), configure: {
                $0.bandSurface = surface
                $0.exportBackground = graphBackground
                $0.isExportTransparent = isTransparent
                // WYSIWYG: honor the orientation the interactive view (or a saved
                // state) had, instead of resetting to the built-in defaults.
                if let orientation = scene.bandSurfaceOrientation {
                    $0.azimuthDegrees = orientation.azimuthDegrees
                    $0.elevationDegrees = orientation.elevationDegrees
                }
            }, to: url, size: size)
        }
        if let dos = scene.densityOfStates, let bands = scene.bandStructure {
            // Both present: one side-by-side image containing both panels. exportGraph
            // routes PDF through writeGraphVectorPDF (true vector for both graphs) and
            // raster-backed SVG/EPS/PS/PNG through the bitmap branch.
            return try exportGraph(
                LinkedGraphsView(frame: NSRect(origin: .zero, size: size),
                                bandView: BandGrapherView(frame: .zero),
                                dosView: DOSGrapherView(frame: .zero),
                                band: bands, dos: dos, bandPresent: true, dosPresent: true),
                configure: {
                    $0.energies = energies
                    $0.exportBackground = graphBackground
                    $0.isExportTransparent = isTransparent
                }, to: url, size: size)
        }
        if let dos = scene.densityOfStates {
            return try exportGraph(DOSGrapherView(frame: NSRect(origin: .zero, size: size)), configure: {
                $0.densityOfStates = dos
                $0.energies = energies
                $0.exportBackground = graphBackground
                $0.isExportTransparent = isTransparent
            }, to: url, size: size)
        }
        if let bands = scene.bandStructure {
            return try exportGraph(BandGrapherView(frame: NSRect(origin: .zero, size: size)), configure: {
                $0.bandStructure = bands
                $0.energies = energies
                $0.exportBackground = graphBackground
                $0.isExportTransparent = isTransparent
            }, to: url, size: size)
        }
        if scene.showColorPlane, !drawsPlaneInScene, let grid = scene.grid2D {
            return try exportGraph(ColorPlaneView(frame: NSRect(origin: .zero, size: size)), configure: {
                $0.grid = grid.values
                $0.physicalSpan = Array(grid.vec.prefix(2))
                $0.zLabel = grid.ident
                $0.colormap = scene.colorPlaneColormap
                $0.contourConfig = ContourConfig(enabled: scene.colorPlaneContourEnabled, count: scene.colorPlaneContourCount)
                $0.exportBackground = graphBackground
                $0.isExportTransparent = isTransparent
            }, to: url, size: size)
        }
        switch url.pathExtension.lowercased() {
        case "pdf", "svg":
            return try TrueVectorExporter.export(scene: scene, camera: camera, to: url, size: size, options: effectiveOptions,
                                                  background: effectiveBackground)
        case "eps", "ps":
            // EPS/PS have no alpha support: reject transparency and flatten.
            if exportOptions?.isTransparent == true {
                throw CLIError.invalid("transparent export is not supported for \(url.pathExtension.uppercased()); use PNG or PDF instead")
            }
            return try RasterExporter.export(scene: scene, camera: camera, to: url, size: size, options: effectiveOptions,
                                              background: effectiveBackground)
        case "png":
            return try PngExporter.export(scene: scene, camera: camera, to: url, size: size, options: effectiveOptions,
                                           background: Self.color(from: effectiveBackground),
                                           transparent: exportOptions?.isTransparent ?? false)
        default:
            throw CLIError.invalid("unsupported export extension: \(url.pathExtension)")
        }
    }

    @MainActor
    static func exportGraph<View: NSView>(_ view: View, configure: (View) -> Void,
                                           to url: URL, size: CGSize,
                                           background: (r: Double, g: Double, b: Double, a: Double)? = nil) throws -> CGImage {
        let (width, height) = try validatedExportSize(size)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw PlotExportError.noImage
        }
        configure(view)
        NSGraphicsContext.saveGraphicsState()
        context.cgContext.translateBy(x: 0, y: CGFloat(height))
        context.cgContext.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: true)
        // Apply custom background if provided (opaque only); otherwise leave transparent.
        if let bg = background, bg.a > 0 {
            context.cgContext.setFillColor(red: bg.r, green: bg.g, blue: bg.b, alpha: bg.a)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        view.draw(view.bounds)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        guard let image = bitmap.cgImage else { throw PlotExportError.noImage }
        switch url.pathExtension.lowercased() {
        case "pdf":
            // True vector: draw the graph view directly into a CGContext PDF page so
            // band/DOS/color-plane exports are real vector. Fall back to the raster
            // wrap on any failure so export never crashes.
            do {
                try writeGraphVectorPDF(view, to: url, size: size, background: background)
            } catch {
                try RasterExporter.write(cgImage: image, to: url, size: size)
            }
        case "svg", "eps", "ps":
            try RasterExporter.write(cgImage: image, to: url, size: size)
        case "png":
            try PngExporter.write(cgImage: image, to: url)
        default:
            // A non-pdf/svg/eps/ps/png extension must not silently write PNG bytes;
            // report the truthful unsupported-format reason (matches the outer gate).
            throw CLIError.invalid("unsupported export extension: \(url.pathExtension)")
        }
        return image
    }

    /// Draw a graph view directly into a CGContext PDF page for true vector output.
    /// The view is drawn through a flipped NSGraphicsContext with the same
    /// translate/scale convention as the bitmap branch in `exportGraph`.
    static func writeGraphVectorPDF<View: NSView>(_ view: View, to url: URL,
                                                           size: CGSize,
                                                           background: (r: Double, g: Double, b: Double, a: Double)?) throws {
        let (width, height) = try validatedExportSize(size)
        var mediaBox = CGRect(x: 0, y: 0, width: width, height: height)
        let data = NSMutableData()
        let info: [CFString: Any] = [kCGPDFContextCreator: "mcrysden"]
        guard let consumer = CGDataConsumer(data: data),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, info as CFDictionary) else {
            throw TrueVectorExportError.noContext
        }
        ctx.beginPDFPage(nil)
        if let bg = background, bg.a > 0 {
            ctx.setFillColor(red: bg.r, green: bg.g, blue: bg.b, alpha: bg.a)
            ctx.fill(mediaBox)
        }
        NSGraphicsContext.saveGraphicsState()
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        nsCtx.cgContext.translateBy(x: 0, y: CGFloat(height))
        nsCtx.cgContext.scaleBy(x: 1, y: -1)
        // Only the flipped context assignment is needed: the labels/graph
        // expect a top-left-origin (isFlipped) coordinate system.
        let flipped = NSGraphicsContext(cgContext: nsCtx.cgContext, flipped: true)
        NSGraphicsContext.current = flipped
        view.draw(view.bounds)
        nsCtx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
        try (data as Data).write(to: url, options: .atomic)
    }
}
