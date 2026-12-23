import CoreGraphics
import Metal
import simd
import XCTest
@testable import MolVisApp

/// Checks single pixels, so that each setting is known to reach the picture.
final class RenderAppearanceTests: XCTestCase {
    private let size = 128
    private let red = SIMD3<Float>(1, 0, 0), blue = SIMD3<Float>(0, 0, 1)

    /// Each atom colors its share of a bond, in proportion to the covalent radii.
    func testBondsHaveTheColorsOfBothAtoms() throws {
        var scene = twoAtoms()
        scene.elementOverrides = [6: ElementOverride(colorHex: "#FF0000", covalentRadius: 0.5),
                                  8: ElementOverride(colorHex: "#0000FF", covalentRadius: 0.5)]
        for mode in [DisplayMode.ballStick, .wireFrame, .ballStick2D, .line2D] {
            scene.displayMode = mode
            let image = try render(scene)
            XCTAssertEqual(image.color(at: SIMD3(-0.3, 0, 0)), red, "\(mode)")
            XCTAssertEqual(image.color(at: SIMD3(0.3, 0, 0)), blue, "\(mode)")
        }
        // Three quarters of the bond belong to an atom three times as large.
        scene.displayMode = .wireFrame
        scene.elementOverrides[6]?.covalentRadius = 1.5
        XCTAssertEqual(try render(scene).color(at: SIMD3(0.3, 0, 0)), red)
        XCTAssertEqual(try render(scene).color(at: SIMD3(1.2, 0, 0)), blue)

        scene.selectedAtoms = [1]
        XCTAssertEqual(try render(scene).color(at: SIMD3(1.2, 0, 0)), Renderer.selectionColor)
        scene.unicolorBonds = true
        scene.unicolorBondHex = "#00FF00"
        XCTAssertEqual(try render(scene).color(at: SIMD3(1.2, 0, 0)), SIMD3(0, 1, 0))

        scene.unicolorBonds = false
        scene.selectedAtoms = []
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bond-\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: url) }
        let export = try TrueVectorExporter.export(scene: scene, camera: camera, to: url,
                                                   size: CGSize(width: size, height: size))
        let vector = try Picture(export, camera: camera)
        XCTAssertEqual(vector.color(at: SIMD3(0.3, 0, 0)), red)
        XCTAssertEqual(vector.color(at: SIMD3(1.2, 0, 0)), blue)
    }

    /// Zooming in with an orthographic camera moves the eye into the structure.
    func testZoomKeepsWhatIsInFrontOfTheEye() throws {
        var scene = twoAtoms()
        scene.atoms[0].coord = SIMD3(0, 0, 30)
        scene.elementOverrides = [6: ElementOverride(colorHex: "#FF0000")]
        XCTAssertFalse(camera.perspective)
        XCTAssertEqual(try render(scene).color(at: .zero), red)
    }

    // MARK: Helpers

    /// Looks along the z axis at the origin.
    private var camera: Camera {
        var camera = Camera()
        camera.distance = 8
        return camera
    }

    /// A bond along the x axis, evenly lit so that colors come out unchanged.
    private func twoAtoms() -> MolVisApp.Scene {
        var scene = MolVisApp.Scene()
        scene.atoms = [Atom(coord: SIMD3(-1.5, 0, 0), atomicNumber: 6, label: "C"),
                       Atom(coord: SIMD3(1.5, 0, 0), atomicNumber: 8, label: "O")]
        scene.bonds = [Bond(i: 0, j: 1)]
        scene.showAxes = false
        scene.lighting.ambient = 1
        scene.lighting.diffuse = 0
        scene.lighting.specular = 0
        return scene
    }

    private func render(_ scene: MolVisApp.Scene) throws -> Picture {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal not available") }
        let renderer = try Renderer(device: device)
        renderer.scene = scene
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size,
                                                                  mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let target = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let commands = try XCTUnwrap(renderer.commandQueue.makeCommandBuffer())
        let viewport = MTLViewport(originX: 0, originY: 0, width: Double(size), height: Double(size), znear: 0, zfar: 1)
        XCTAssertTrue(renderer.encode(to: commands, target: target, viewport: viewport, camera: camera))
        commands.commit()
        commands.waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        target.getBytes(&pixels, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
        return Picture(pixels: pixels, size: size, camera: camera)
    }
}

/// A square picture whose pixels are looked up by the point in space they show.
struct Picture {
    let pixels: [UInt8]
    let size: Int
    let camera: Camera

    init(pixels: [UInt8], size: Int, camera: Camera) {
        self.pixels = pixels
        self.size = size
        self.camera = camera
    }

    init(_ image: CGImage, camera: Camera) throws {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        try XCTUnwrap(context).draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        self.init(pixels: bytes, size: image.width, camera: camera)
    }

    func color(at point: SIMD3<Float>) -> SIMD3<Float> {
        let clip = camera.projectionMatrix(aspect: 1) * camera.viewMatrix() * SIMD4<Float>(point, 1)
        let column = Int((clip.x / clip.w + 1) / 2 * Float(size))
        let row = Int((1 - clip.y / clip.w) / 2 * Float(size))
        let start = (row * size + column) * 4
        let bytes = pixels[start..<start + 3].map { (Float($0) / 255 * 10).rounded() / 10 }
        return SIMD3(bytes[0], bytes[1], bytes[2])
    }
}
