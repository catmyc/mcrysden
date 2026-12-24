import AppKit
import Metal
import MetalKit
import simd

/// Vector-format export (PDF / EPS / PS / SVG) mirroring `PngExporter`'s
/// `export(scene:camera:to:size:)` signature, so the App-side dispatch is a
/// one-line format switch.
///
/// All formats render the scene once to a high-resolution offscreen raster via
/// the shared `Renderer.encode(to:target:viewport:camera:)` path, then wrap the
/// pixels in a vector container:
///   - PDF  : a `CGContext` PDF consumer, one page, bitmap drawn into it.
///   - SVG  : a minimal SVG wrapper around a base64-encoded PNG `<image>`.
///   - EPS  : a minimal EPSF-3.0 document with a hex-encoded `colorimage`.
enum RasterExportError: Error {
    case noTex, noCGImage, noContext, noData, unsupported
}

/// PDF / EPS / PS / SVG export. The scene is rendered once to a high-res
/// offscreen *raster* via the shared `Renderer.encode(...)` path, then the
/// pixels are wrapped in a vector container (PDF: a bitmap drawn into a
/// CGContext page; SVG: a base64 PNG `<image>`; EPS: a hex `colorimage`).
/// This is raster-in-a-vector-wrapper, not true primitive (GL2PS-style)
/// vector output — the name reflects that honestly.
enum RasterExporter {
    /// Maximum per-axis render dimension. Matches the Metal maximum 2D texture
    /// size on macOS (16384); exports are refused above this rather than silently
    /// producing a texture the device cannot allocate.
    static let maxAxisDimension: CGFloat = 16_384

    /// Render the scene to a vector container (PDF/SVG/EPS/PS) at `size`. Returns the
    /// CGImage raster that was wrapped, so a caller can validate pixel content (used by
    // the export tests) across all formats — not just the written file's byte size.
    @discardableResult
    static func export(scene: Scene, camera: Camera?, to url: URL, size: CGSize,
                       options: RenderExportOptions = RenderExportOptions(),
                       background: (r: Double, g: Double, b: Double, a: Double)? = nil) throws -> CGImage {
        let clearColor = background.map { MTLClearColorMake($0.r, $0.g, $0.b, $0.a) }
        let image = try PngExporter.picture(of: scene, camera: camera, size: size, options: options,
                                            clearColor: clearColor)
        try write(cgImage: image, to: url, size: size)
        return image
    }

    /// Wrap an already-rendered AppKit graph in the requested vector container.
    static func write(cgImage: CGImage, to url: URL, size: CGSize) throws {
        let (w, h) = try PngExporter.pixelSize(size)
        guard w == cgImage.width, h == cgImage.height else { throw RasterExportError.noTex }
        switch url.pathExtension.lowercased() {
        case "pdf": try emitPDF(cgImage: cgImage, w: w, h: h, to: url)
        case "svg": try emitSVG(cgImage: cgImage, w: w, h: h, to: url)
        case "eps", "ps": try emitEPS(cgImage: cgImage, w: w, h: h, to: url)
        default: throw RasterExportError.unsupported
        }
    }

    // MARK: PDF

    private static func emitPDF(cgImage: CGImage, w: Int, h: Int, to url: URL) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: w, height: h)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw RasterExportError.noContext
        }
        ctx.beginPDFPage(nil)
        ctx.draw(cgImage, in: mediaBox)
        ctx.endPDFPage()
        ctx.closePDF()
        try (data as Data).write(to: url, options: .atomic)
    }

    // MARK: SVG (base64 PNG wrapper)

    private static func emitSVG(cgImage: CGImage, w: Int, h: Int, to url: URL) throws {
        let pngData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(pngData, "public.png" as CFString, 1, nil) else {
            throw RasterExportError.noContext
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { throw RasterExportError.noData }
        let b64 = (pngData as Data).base64EncodedString()
        let svg = """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"
             width="\(w)" height="\(h)" viewBox="0 0 \(w) \(h)">
          <image width="\(w)" height="\(h)" xlink:href="data:image/png;base64,\(b64)"/>
        </svg>
        """
        try svg.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: EPS / PostScript (hex-encoded colorimage)

    /// What comes before the pixels. `isPlaced` is for EPS files, which other programs place on a page of
    /// theirs. A PS file sets the size of its own page.
    static func postScriptHeader(w: Int, h: Int, isPlaced: Bool) -> String {
        let setup = "%%BeginSetup\n<< /PageSize [\(w) \(h)] >> setpagedevice\n%%EndSetup\n"
        // `colorimage` fills a square of one point, which `scale` makes as large as the page.
        return """
        %!PS-Adobe-3.0\(isPlaced ? " EPSF-3.0" : "")
        %%BoundingBox: 0 0 \(w) \(h)
        %%LanguageLevel: 2
        %%Pages: 1
        %%EndComments
        \(isPlaced ? "" : setup)%%Page: 1 1
        gsave
        \(w) \(h) scale
        /picstr \(w * 3) string def
        \(w) \(h) 8 [\(w) 0 0 \(-h) 0 \(h)]
        { currentfile picstr readhexstring pop } false 3 colorimage

        """
    }

    private static func emitEPS(cgImage: CGImage, w: Int, h: Int, to url: URL) throws {
        guard let providerData = cgImage.dataProvider?.data,
              let ptr = CFDataGetBytePtr(providerData) else {
            throw RasterExportError.noCGImage
        }
        // Validate the source dimensions before raster allocation: a mismatch between
        // the declared size and the actual image would read past the pixel buffer.
        let bpr = cgImage.bytesPerRow
        guard w > 0, h > 0, w == cgImage.width, h == cgImage.height, bpr >= w * 4 else {
            throw RasterExportError.noCGImage
        }
        // Stream into a TEMPORARY file next to the destination, then replace the
        // destination atomically. `replaceItem` restores the original destination if
        // placing the new item ever fails, so a valid existing file is never deleted
        // before the replacement is guaranteed. On any write error the temp file is
        // removed, so the output path never holds a truncated document.
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(ProcessInfo.processInfo.globallyUniqueString + ".eps.tmp")
        try? FileManager.default.removeItem(at: tmp)
        guard FileManager.default.createFile(atPath: tmp.path, contents: nil) else {
            throw RasterExportError.noData
        }
        var moved = false
        defer {
            if !moved { try? FileManager.default.removeItem(at: tmp) }
        }
        let fh = try FileHandle(forWritingTo: tmp)
        try fh.write(contentsOf: Data(postScriptHeader(w: w, h: h, isPlaced: url.pathExtension.lowercased() == "eps").utf8))
        let tbl: [UInt8] = [0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
                            0x38, 0x39, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66]
        var rowBuf = [UInt8]()
        rowBuf.reserveCapacity(w * 6 + 1)
        for y in 0..<h {
            let base = y * bpr
            rowBuf.removeAll(keepingCapacity: true)
            for x in 0..<w {
                let i = base + x * 4
                rowBuf.append(tbl[Int(ptr[i] >> 4)])
                rowBuf.append(tbl[Int(ptr[i] & 0xF)])
                rowBuf.append(tbl[Int(ptr[i+1] >> 4)])
                rowBuf.append(tbl[Int(ptr[i+1] & 0xF)])
                rowBuf.append(tbl[Int(ptr[i+2] >> 4)])
                rowBuf.append(tbl[Int(ptr[i+2] & 0xF)])
            }
            rowBuf.append(0x0A)
            try fh.write(contentsOf: rowBuf)
        }
        // Without showpage a printer gives out nothing; programs that place an EPS ignore it.
        guard let trailerData = "grestore\nshowpage\n%%EOF\n".data(using: .utf8) else { throw RasterExportError.noData }
        try fh.write(contentsOf: trailerData)
        try fh.close()
        // replaceItem requires an existing destination. New exports therefore move
        // the completed temporary into place; overwrites retain replacement's
        // rollback semantics so an old valid document survives any failure.
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.replaceItem(at: url, withItemAt: tmp, backupItemName: nil,
                                                options: [], resultingItemURL: nil)
        } else {
            try FileManager.default.moveItem(at: tmp, to: url)
        }
        moved = true
    }


}
