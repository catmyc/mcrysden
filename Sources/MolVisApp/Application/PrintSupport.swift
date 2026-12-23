import AppKit

/// Sizes and pictures for printing. A plot is drawn anew for the page; the scene is printed like an
/// exported image.
enum PrintSupport {
    enum PrintError: Error, LocalizedError {
        case invalidPageSize(String)
        case pixelCapExceeded
        case noImage

        var errorDescription: String? {
            switch self {
            case .invalidPageSize(let message): return message
            case .pixelCapExceeded: return "Print dimensions exceed the 16 million pixel cap"
            case .noImage: return "Could not create an image from the printed output"
            }
        }
    }

    /// Render scale: 2 pixels per point. At 72 points/inch this yields 144 DPI,
    /// a good balance between sharpness and the total-pixel cap.
    static let scale: CGFloat = 2.0

    /// Total-pixel cap shared with the PNG/vector exporters.
    static let maxTotalPixels = 16_000_000

    /// Per-axis texture dimension cap matching the Metal maximum 2D texture size.
    static let maxAxisDimension: Int = 16_384

    /// The printable page rect for a print info: paper size minus margins.
    static func pageRect(for printInfo: NSPrintInfo) -> NSRect {
        let paper = printInfo.paperSize
        let vertical = printInfo.topMargin + printInfo.bottomMargin
        let horizontal = printInfo.leftMargin + printInfo.rightMargin
        return NSRect(x: 0, y: 0,
                      width: max(0, paper.width - horizontal),
                      height: max(0, paper.height - vertical))
    }

    /// Validate a page rect and return the pixel dimensions at the render scale.
    /// Throws on non-finite/non-positive sizes, Int overflow, or exceeding the
    /// per-axis / total-pixel caps — never traps.
    static func pixelDimensions(for pageRect: NSRect,
                                scale: CGFloat = scale) throws -> (width: Int, height: Int) {
        guard pageRect.width.isFinite, pageRect.height.isFinite,
              pageRect.width > 0, pageRect.height > 0 else {
            throw PrintError.invalidPageSize("page size must be finite and positive")
        }
        let pixelWidth = pageRect.width * scale
        let pixelHeight = pageRect.height * scale
        guard pixelWidth.isFinite, pixelHeight.isFinite,
              pixelWidth > 0, pixelHeight > 0,
              pixelWidth <= CGFloat(Int.max), pixelHeight <= CGFloat(Int.max) else {
            throw PrintError.invalidPageSize("page size is not representable in pixels")
        }
        let width = Int(pixelWidth.rounded())
        let height = Int(pixelHeight.rounded())
        guard width >= 1, height >= 1 else {
            throw PrintError.invalidPageSize("page rounds to zero pixels")
        }
        guard width <= maxAxisDimension, height <= maxAxisDimension else {
            throw PrintError.invalidPageSize("page exceeds the maximum texture dimension")
        }
        let total = width.multipliedReportingOverflow(by: height)
        guard !total.overflow, total.partialValue <= maxTotalPixels else {
            throw PrintError.pixelCapExceeded
        }
        return (width, height)
    }

    // MARK: - Graph view

    /// Render a graph view (band/DOS/color-plane) to a printable image at the
    /// page rect. The view draws itself into a bitmap at print resolution; a
    /// white background is filled first so the graph reads on paper.
    ///
    /// The view is temporarily resized to the pixel dimensions so its
    /// `draw(_:)` fills the bitmap at print resolution. The original frame is
    /// restored in `defer`. This is safe because: (1) the resize and draw are
    /// synchronous on the main thread, with no run-loop turn in between; (2)
    /// `draw(_:)` is called directly — not `display()` — so AppKit does not
    /// schedule an automatic redraw that could observe the temporary frame;
    /// (3) the frame is restored before any layout pass can run. The caller
    /// must be on the main thread.
    static func renderGraph<View: NSView>(_ view: View,
                                          pageRect: NSRect,
                                          scale: CGFloat = scale) throws -> NSImage {
        let (width, height) = try pixelDimensions(for: pageRect, scale: scale)
        let pixelSize = NSSize(width: width, height: height)

        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                                            pixelsWide: width, pixelsHigh: height,
                                            bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else {
            throw PrintError.noImage
        }
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw PrintError.noImage
        }

        let originalFrame = view.frame
        view.setFrameSize(pixelSize)
        defer { view.setFrameSize(originalFrame.size) }

        NSGraphicsContext.saveGraphicsState()
        context.cgContext.translateBy(x: 0, y: CGFloat(height))
        context.cgContext.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: true)

        // Opaque white paper background.
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        view.draw(view.bounds)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()

        guard let cgImage = bitmap.cgImage else { throw PrintError.noImage }
        let image = NSImage(size: pixelSize)
        image.addRepresentation(NSBitmapImageRep(cgImage: cgImage))
        return image
    }
}
