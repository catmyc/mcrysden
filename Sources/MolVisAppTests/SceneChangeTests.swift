import Metal
import simd
import XCTest
@testable import MolVisApp

/// Applies single changes to a scene that shows a bit of everything. Each must be visible, and a
/// renderer that keeps its buffers must draw the same picture as a new one.
final class SceneChangeTests: XCTestCase {
    private typealias Change = (name: String, apply: (inout MolVisApp.Scene) -> Void)

    private static let structure: [Change] = [
        ("moved atom", { $0.atoms[0].coord += SIMD3(0.5, 0.3, 0.2) }),
        ("element", { $0.atoms[0].atomicNumber = 26 }),
        ("no bonds", { $0.bonds = [] }),
        ("bond factor", { $0 = $0.withBondFactor(0.8) }),
        ("cell", { $0.cell?.a *= 1.2 }),
        ("supercell", { $0 = $0.widenSuperCell(SuperCell(n1: 2, n2: 1, n3: 1)) }),
        ("periodicity", { $0.periodicDim = 2 }),
        ("repetition", { $0.repetitionMode = .asymmetricUnit }),
        ("slab", { $0.slab = Slab(planeA: Plane(h: 0, k: 0, l: 1, distance: 0.1), planeB: Plane(h: 0, k: 0, l: 1, distance: 0.6)) }),
        ("clip plane", { $0.clipPlane = ClipPlane(enabled: true, h: 0, k: 1, l: 0, distance: 0.4) }),
        ("selection", { $0.selectedAtoms = [0] }),
        ("measurement", { $0.selectedAtoms = [0, 1]; $0.measurementMode = .angle })
    ]

    private static let appearance: [Change] = [
        ("atom scale", { $0.atomScale = 0.7 }),
        ("bond radius", { $0.bondRadius = 0.3 }),
        ("one bond color", { $0.unicolorBonds = true; $0.unicolorBondHex = "#FF00FF" }),
        ("color override", { $0.elementOverrides = [16: ElementOverride(colorHex: "#00FF00")] }),
        ("radius override", { $0.elementOverrides = [16: ElementOverride(covalentRadius: 3)] }),
        ("color scheme", { $0.atomColorScheme = .coordination }),
        ("cell frame", { $0.showCellFrame = false }),
        ("cell rods", { $0.cellRodsEnabled = true }),
        ("axes", { $0.showAxes = false }),
        ("structure", { $0.showStructure = false }),
        ("background", { $0.background = "#336699" }),
        ("gradient", { $0.backgroundType = .gradient_top; $0.background = "#336699" }),
        ("light direction", { $0.lighting.azimuth = 10 }),
        ("second light", { $0.lights = [SceneLightSource(), SceneLightSource(azimuth: 20, elevation: 10, colorHex: "#FF0000")] }),
        ("opacity", { $0.opacity = 0.5 }),
        ("line width", { $0.lineWidth = 4 }),
        ("depth cueing", { $0.depthCueingStrength = 0.6 }),
        ("ambient occlusion", { $0.aoStrength = 0.6 }),
        ("shadows", { $0.shadowStrength = 0.6 }),
        ("antialiasing", { $0.msaaSampleCount = 4 }),
        ("stereo", { $0.anaglyphMode = .redCyan })
    ]

    private static let extras: [Change] = [
        ("isosurface level", { $0.isoLevel = 0.6 }),
        ("isosurface list", { $0.isoSurfaces = [IsoSurfaceSpec(level: 0.5, colorHex: "#FF8800", sign: 1, enabled: true)] }),
        ("no isosurface", { $0.showIsoSurface = false }),
        ("no field", { $0.scalarField = nil }),
        ("slice", { $0.volumeSlices = [VolumeSlice(enabled: true, h: 0, k: 0, l: 1, distance: 0.9)] }),
        ("no plane", { $0.showColorPlane = false }),
        ("colormap", { $0.colorPlaneColormap = .inferno }),
        ("contours", { $0.colorPlaneContourEnabled = true }),
        ("no forces", { $0.showForces = false }),
        ("force scale", { $0.forceScale *= 2 }),
        ("forces", { $0.atoms[0].force = SIMD3(1, 1, 1) }),
        ("hydrogen bonds", { $0.hbondSettings.enabled = true
            $0.hbondPairs = [HbondPair(donor: 0, hydrogen: 5, acceptor: 2, acceptorImage: nil)] }),
        ("molecular surface", { $0.molecularSurfaceSettings.enabled = true }),
        ("Brillouin zone", { $0.showBrillouinZone = true })
    ]

    func testStructureChanges() throws { try check(Self.structure) }
    func testAppearanceChanges() throws { try check(Self.appearance) }
    func testDataChanges() throws { try check(Self.extras) }

    /// Also covers the display modes, which decide which buffers are needed at all.
    func testDisplayModes() throws {
        try check(DisplayMode.allCases.filter { $0 != .ballStick }.map { mode in ("\(mode)", { $0.displayMode = mode }) })
    }

    // MARK: Helpers

    private func check(_ changes: [Change], file: StaticString = #filePath, line: UInt = #line) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal not available") }
        let base = try crystal()
        let kept = try Renderer(device: device)
        let before = try picture(of: base, kept)
        for change in changes {
            var next = base
            change.apply(&next)
            let updated = try picture(of: next, kept)
            let expected = try picture(of: next, Renderer(device: device))
            XCTAssertEqual(difference(updated, expected), 0, "\(change.name) left old buffers in use", file: file, line: line)
            XCTAssertGreaterThan(difference(updated, before), 0, "\(change.name) is not visible", file: file, line: line)
            XCTAssertEqual(difference(try picture(of: base, kept), before), 0, "undoing \(change.name)", file: file, line: line)
        }
    }

    /// Zinc blende with a field, a plane of data and forces.
    private func crystal() throws -> MolVisApp.Scene {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        var scene = MolVisApp.Scene(loaded: try Parser.load(fixtures.appendingPathComponent("crystal_ZnS.r1")))
        scene = scene.withBondFactor(1.2)
        let edge: Float = 5.4, count = 12
        var values: [Float] = []
        for z in 0..<count { for y in 0..<count { for x in 0..<count {
            let place = SIMD3<Float>(Float(x), Float(y), Float(z)) / Float(count - 1)
            values.append(1 - 2 * simd_distance(place, SIMD3(0.8, 0.8, 0.5)))
        } } }
        scene.scalarField = ScalarField(nx: count, ny: count, nz: count, origin: .zero,
                                        vec: [SIMD3(edge, 0, 0), SIMD3(0, edge, 0), SIMD3(0, 0, edge)],
                                        values: values, minValue: -2, maxValue: 1)
        scene.showIsoSurface = true
        scene.isoLevel = 0.75
        scene.grid2D = Grid2D(cols: 3, rows: 3, origin: SIMD3(0, -2, 0), vec: [SIMD3(edge, 0, 0), SIMD3(0, 0, edge)],
                              values: [[0, 1, 2], [1, 3, 1], [2, 1, 0]], minValue: 0, maxValue: 3, ident: "")
        scene.showColorPlane = true
        scene.colorPlaneContourEnabled = false
        let forces = [SIMD3<Float>](repeating: SIMD3(0, 0.02, 0.01), count: scene.atoms.count)
        scene.forceSet = ForceSet(forces: forces, totalForce: nil, totalEnergy: nil, stress: nil, nIterations: 1)
        for index in forces.indices { scene.atoms[index].force = forces[index] }
        scene.showForces = true
        scene.showCellFrame = true
        scene.showAxes = true
        return scene
    }

    private func picture(of scene: MolVisApp.Scene, _ renderer: Renderer) throws -> [UInt8] {
        renderer.scene = scene
        let width = 200, height = 150
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        let target = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
        let commands = try XCTUnwrap(renderer.commandQueue.makeCommandBuffer())
        var camera = Camera()
        camera.center = SIMD3(2.7, 2.7, 2.7)
        camera.distance = 8
        camera.rotation = simd_quatf(angle: 0.6, axis: simd_normalize(SIMD3(1, 1, 0)))
        XCTAssertTrue(renderer.encode(to: commands, target: target, viewport: MTLViewport(
            originX: 0, originY: 0, width: Double(width), height: Double(height), znear: 0, zfar: 1), camera: camera))
        commands.commit()
        commands.waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return pixels
    }

    /// Number of color values that differ clearly. The GPU may draw a few pixels at an edge up to
    /// 9 levels differently when it draws the same buffers again.
    private func difference(_ first: [UInt8], _ second: [UInt8]) -> Int {
        zip(first, second).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) > 16 ? 1 : 0) }
    }

    func testZZDebug() throws {
        let device = MTLCreateSystemDefaultDevice()!
        var next = try crystal().widenSuperCell(SuperCell(n1: 2, n2: 1, n3: 1))
        for oneColor in [false, true] {
            next.unicolorBonds = oneColor
            let r = try Renderer(device: device)
            let first = try picture(of: next, r)
            for round in 0..<4 { print("DEBUG unchanged scene, one color:", oneColor, round, zip(try picture(of: next, r), first).filter { $0 != $1 }.count) }
        }
    }
}
