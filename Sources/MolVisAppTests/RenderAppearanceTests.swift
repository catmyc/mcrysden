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

    /// All lights that are switched on count, each with its own color, direction and brightness.
    func testEveryLightShines() throws {
        var scene = balls([.zero])
        scene.lighting.ambient = 0
        scene.lighting.diffuse = 1
        scene.lights = [SceneLightSource(azimuth: 0, elevation: 0, colorHex: "#FF0000"),
                        SceneLightSource(azimuth: 180, elevation: 0, intensity: 0.5, colorHex: "#0000FF")]
        // The normal at this place leans to the side by a cosine of 0.8.
        let right = SIMD3<Float>(1.6, 0, 0), left = -right
        XCTAssertEqual(try render(scene).color(at: right), SIMD3(0.8, 0, 0))
        XCTAssertEqual(try render(scene).color(at: left), SIMD3(0, 0, 0.4))
        // The lights belong to the viewer and not to the structure.
        var turned = camera
        turned.rotation = simd_quatf(angle: 1, axis: SIMD3(0, 1, 0))
        XCTAssertEqual(try render(scene, from: turned).pixels, try render(scene).pixels)
        scene.lights[0].enabled = false
        XCTAssertEqual(try render(scene).color(at: right), .zero)

        // A white light of normal brightness looks like a scene without a list of lights.
        scene.lighting = Lighting(specular: 0.5, azimuth: 30, elevation: 20)
        scene.lights = [SceneLightSource(azimuth: 30, elevation: 20)]
        let listed = try render(scene)
        scene.lights = []
        XCTAssertEqual(try render(scene).pixels, listed.pixels)
        XCTAssertEqual(listed.color(at: left).x, 0.3, "ambient light only")
    }

    func testShadowsHideTheLight() throws {
        // The light comes from the right front, where the second ball is in its way.
        var scene = balls([.zero, SIMD3(4, 0, 4)])
        scene.lighting = Lighting(ambient: 0.2, diffuse: 0.8, azimuth: 0, elevation: 45)
        let shaded = SIMD3<Float>(2, 0, 2) / Float(2).squareRoot()
        XCTAssertEqual(try render(scene).color(at: shaded), .one)
        scene.shadowStrength = 1
        XCTAssertEqual(try render(scene).color(at: shaded), SIMD3(repeating: 0.2))
        XCTAssertEqual(try render(scene).color(at: SIMD3(4, 0, 4) + shaded), .one, "nothing is in front of this one")
        scene.shadowStrength = 0.5
        XCTAssertEqual(try render(scene).color(at: shaded), SIMD3(repeating: 0.6))
        // A structure that is seen through lets the light pass.
        scene.opacity = 0.99
        XCTAssertGreaterThan(try render(scene).color(at: shaded).x, 0.9)
    }

    func testNeighborsTakeLightFromAllSides() throws {
        let ring = [SIMD3<Float>(4, 0, 0), SIMD3(-4, 0, 0), SIMD3(0, 4, 0), SIMD3(0, -4, 0)]
        var scene = balls([.zero] + ring)
        XCTAssertEqual(try render(scene).color(at: .zero), .one)
        scene.aoStrength = 1
        let closed = try render(scene).color(at: .zero).x
        XCTAssertEqual(closed, 0.8, accuracy: 0.11)
        // The outside of the ring is open, its inside is not.
        let picture = try render(scene)
        XCTAssertGreaterThan(picture.color(at: SIMD3(5.6, 0, 0)).x, picture.color(at: SIMD3(2.4, 0, 0)).x)
        scene.atoms.removeSubrange(1...)
        XCTAssertEqual(try render(scene).color(at: .zero), .one, "nothing is near a single ball")
    }

    func testDepthCueingFadesTheBack() throws {
        var scene = balls([SIMD3(-4, 0, 10), SIMD3(4, 0, -10)])
        scene.background = "#000000"
        scene.depthCueingStrength = 1
        let picture = try render(scene)
        XCTAssertGreaterThan(picture.color(at: SIMD3(-4, 0, 0)).x, 0.8)
        XCTAssertLessThan(picture.color(at: SIMD3(4, 0, 0)).x, 0.3)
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

    /// White balls with a radius of 2 Å in an even light.
    private func balls(_ centers: [SIMD3<Float>]) -> MolVisApp.Scene {
        var scene = twoAtoms()
        scene.atoms = centers.map { Atom(coord: $0, atomicNumber: 6, label: "C") }
        scene.bonds = []
        scene.displayMode = .spaceFill
        scene.elementOverrides = [6: ElementOverride(colorHex: "#FFFFFF", vdwRadius: 2)]
        return scene
    }

    private func render(_ scene: MolVisApp.Scene, from view: Camera? = nil) throws -> Picture {
        let camera = view ?? self.camera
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
