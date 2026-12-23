import AppKit
import simd
import XCTest
@testable import MolVisApp

/// The pixels of a plot, drawn the way `App.exportGraph` draws it: row 0 is at the top.
struct PlotPixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    @MainActor
    init(_ view: NSView) throws {
        try self.init(size: view.bounds.size) { context in
            context.translateBy(x: 0, y: view.bounds.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            view.draw(view.bounds)
        }
    }

    init(_ image: CGImage) throws {
        let size = CGSize(width: image.width, height: image.height)
        try self.init(size: size) { $0.draw(image, in: CGRect(origin: .zero, size: size)) }
    }

    private init(size: CGSize, draw: (CGContext) -> Void) throws {
        width = Int(size.width)
        height = Int(size.height)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap)).cgContext
        NSGraphicsContext.saveGraphicsState()
        draw(context)
        NSGraphicsContext.restoreGraphicsState()
        bytes = Array(UnsafeBufferPointer(start: try XCTUnwrap(bitmap.bitmapData), count: width * height * 4))
    }

    /// Red, green, blue and alpha, 0 to 255.
    subscript(x: Int, y: Int) -> SIMD4<Float> {
        let start = (y * width + x) * 4
        return SIMD4(Float(bytes[start]), Float(bytes[start + 1]), Float(bytes[start + 2]), Float(bytes[start + 3]))
    }

    /// The places whose colour satisfies `matches`.
    func places(where matches: (SIMD4<Float>) -> Bool) -> [(x: Int, y: Int)] {
        var places: [(x: Int, y: Int)] = []
        for y in 0..<height {
            for x in 0..<width where matches(self[x, y]) { places.append((x, y)) }
        }
        return places
    }

    /// Whether the outermost pixels all have the colour of the background. A label that is cut off
    /// leaves some of its pixels there.
    var hasEmptyBorder: Bool {
        let background = self[0, 0]
        let rows = (0..<width).flatMap { [self[$0, 0], self[$0, height - 1]] }
        let columns = (0..<height).flatMap { [self[0, $0], self[width - 1, $0]] }
        return (rows + columns).allSatisfy { simd_distance($0, background) < 6 }
    }
}
