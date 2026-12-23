import AppKit
import Metal
import simd

/// PDF and SVG files. Atoms, bonds and surfaces are a picture from the shared render path. All lines
/// are drawn over it as vectors, except where something hides them, and labels are texts.
///
/// EPS and PS files contain nothing but the picture; see `RasterExporter`.
enum TrueVectorExporter {
    /// Writes the scene and returns the picture inside the file, which has no labels.
    @discardableResult
    static func export(scene: Scene, camera: Camera?, to url: URL, size: CGSize,
                       options: RenderExportOptions = RenderExportOptions(),
                       background: (r: Double, g: Double, b: Double, a: Double)? = nil) throws -> CGImage {
        let type = url.pathExtension.lowercased()
        guard type == "pdf" || type == "svg" else { throw TrueVectorExportError.unsupported }
        // The two views of an anaglyph have lines of their own, and depth cueing fades lines, so
        // both keep them in the picture only.
        let isPlain = scene.anaglyphMode == .off && scene.depthCueingStrength == 0
        let recorder = isPlain ? LineRecorder() : nil
        var renderer: Renderer?
        let clearColor = background.map { MTLClearColorMake($0.r, $0.g, $0.b, $0.a) }
        let image = try PngExporter.draw(scene, camera: camera, size: size, options: options,
                                         clearColor: clearColor, recorder: recorder, reusing: &renderer)
        let lines = recorder?.lines() ?? []
        let labels = options.labels.filter(\.isExportable)
        let data = type == "pdf" ? try pdf(image, lines, labels, scale: options.scale)
                                 : try svg(image, lines, labels, scale: options.scale)
        try data.write(to: url, options: .atomic)
        return image
    }

    private static func pdf(_ image: CGImage, _ lines: [PictureLines], _ labels: [LabelOverlayView.Label],
                            scale: CGFloat) throws -> Data {
        var page = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let data = NSMutableData()
        let info = [kCGPDFContextCreator: "mcrysden"] as CFDictionary
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &page, info) else {
            throw TrueVectorExportError.noContext
        }
        context.beginPDFPage(nil)
        context.draw(image, in: page)
        context.saveGState()
        // Lines are measured from the top left corner.
        context.translateBy(x: 0, y: page.height)
        context.scaleBy(x: 1, y: -1)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for group in lines {
            context.setStrokeColor(red: CGFloat(group.color.x), green: CGFloat(group.color.y),
                                   blue: CGFloat(group.color.z), alpha: 1)
            context.setLineWidth(CGFloat(group.width))
            for run in group.runs {
                context.addLines(between: run.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
            }
            context.strokePath()
        }
        context.restoreGState()
        if !labels.isEmpty { LabelOverlayView.draw(labels, in: context, size: page.size, scale: scale) }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    private static func svg(_ image: CGImage, _ lines: [PictureLines], _ labels: [LabelOverlayView.Label],
                            scale: CGFloat) throws -> Data {
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        guard let png else { throw TrueVectorExportError.noData }
        let (width, height) = (image.width, image.height)
        var text = """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
             width="\(width)" height="\(height)" viewBox="0 0 \(width) \(height)">
        <image width="\(width)" height="\(height)" xlink:href="data:image/png;base64,\(png.base64EncodedString())"/>

        """
        for group in lines {
            let path = group.runs.map { run in
                "M " + run.map { "\(number($0.x)) \(number($0.y))" }.joined(separator: " L ")
            }
            text += "<path d=\"\(path.joined(separator: " "))\" fill=\"none\" stroke=\"\(hex(group.color))\" "
                + "stroke-width=\"\(number(group.width))\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>\n"
        }
        if !labels.isEmpty {
            text += "<g transform=\"scale(\(number(Float(scale))))\">\n"
            text += labels.map(LabelOverlayView.svg).joined() + "</g>\n"
        }
        return Data((text + "</svg>\n").utf8)
    }

    private static func number(_ value: Float) -> String { String(format: "%.2f", value) }

    private static func hex(_ color: SIMD3<Float>) -> String {
        let parts = [color.x, color.y, color.z].map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", parts[0], parts[1], parts[2])
    }
}

enum TrueVectorExportError: Error, LocalizedError {
    case noContext, noData, unsupported

    var errorDescription: String? {
        switch self {
        case .noContext: return "could not create the export graphics context"
        case .noData: return "could not write export data"
        case .unsupported: return "the requested export format is unsupported"
        }
    }
}
