import CoreGraphics
import ImageIO
import Metal
import UniformTypeIdentifiers
import XCTest
@testable import MolVisApp

/// Compares offscreen renders with the reference images in `Fixtures/golden`.
///
/// The comparison allows for small differences in edge pixels, so the same
/// references work on different GPUs. When a test fails, the rendered image is
/// saved next to a difference image and both paths are printed. After an
/// intentional visual change, regenerate the references with
/// `MCRYSDEN_REGENERATE=1 swift test --filter SnapshotTests` and look at them.
class Snapshotter: XCTestCase {
    static let width = 200
    static let height = 150
    /// A pixel counts as different when any channel is off by more than this.
    static let channelTolerance = 32
    /// Share of different pixels that is still accepted (antialiased edges).
    static let allowedShare = 0.01

    func assertSnapshot(_ scene: MolVisApp.Scene, camera: Camera? = nil, name: String,
                        file: StaticString = #filePath, line: UInt = #line) throws {
        let pixels = try render(scene, camera: camera ?? scene.defaultCamera())
        let golden = goldenDirectory.appendingPathComponent("\(name).png")
        if ProcessInfo.processInfo.environment["MCRYSDEN_REGENERATE"] == "1" {
            try FileManager.default.createDirectory(at: goldenDirectory, withIntermediateDirectories: true)
            try Self.writePNG(pixels, to: golden)
            print("[snapshot] regenerated \(golden.path)")
            return
        }
        guard let expected = Self.readPNG(golden) else {
            XCTFail("No reference image for \(name). Create it with MCRYSDEN_REGENERATE=1.", file: file, line: line)
            return
        }
        let share = Self.differingShare(pixels, expected)
        guard share > Self.allowedShare else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mcrysden-snapshots")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let actual = folder.appendingPathComponent("\(name).png")
        let difference = folder.appendingPathComponent("\(name)-difference.png")
        try Self.writePNG(pixels, to: actual)
        try Self.writePNG(Self.differenceImage(pixels, expected), to: difference)
        XCTFail(String(format: "Snapshot %@ changed: %.1f%% of the pixels differ. Compare %@ with %@ (difference: %@).",
                       name, share * 100, actual.path, golden.path, difference.path), file: file, line: line)
    }

    private func render(_ scene: MolVisApp.Scene, camera: Camera) throws -> [UInt8] {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal not available") }
        let renderer = try Renderer(device: device)
        renderer.scene = scene
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: Self.width, height: Self.height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let commands = try XCTUnwrap(renderer.commandQueue.makeCommandBuffer())
        let viewport = MTLViewport(originX: 0, originY: 0, width: Double(Self.width),
                                   height: Double(Self.height), znear: 0, zfar: 1)
        XCTAssertTrue(renderer.encode(to: commands, target: texture, viewport: viewport, camera: camera))
        commands.commit()
        commands.waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
        texture.getBytes(&pixels, bytesPerRow: Self.width * 4,
                         from: MTLRegionMake2D(0, 0, Self.width, Self.height), mipmapLevel: 0)
        return pixels
    }

    // MARK: - Comparison

    static func differingShare(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        var different = 0
        for pixel in stride(from: 0, to: a.count, by: 4) {
            let isDifferent = (0..<4).contains { channel in
                abs(Int(a[pixel + channel]) - Int(b[pixel + channel])) > channelTolerance
            }
            if isDifferent { different += 1 }
        }
        return Double(different) / Double(a.count / 4)
    }

    private static func differenceImage(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
        guard a.count == b.count else { return a }
        var out = [UInt8](repeating: 255, count: a.count)
        for pixel in stride(from: 0, to: a.count, by: 4) {
            for channel in 0..<3 {
                let delta = abs(Int(a[pixel + channel]) - Int(b[pixel + channel]))
                out[pixel + channel] = UInt8(min(255, delta * 3))
            }
        }
        return out
    }

    // MARK: - PNG files

    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

    private static func writePNG(_ pixels: [UInt8], to url: URL) throws {
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let image = try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let type = UTType.png.identifier as CFString
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private static func readPNG(_ url: URL) -> [UInt8]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == width, image.height == height else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: colorSpace, bitmapInfo: bitmapInfo) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    private var goldenDirectory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/golden")
    }
}
