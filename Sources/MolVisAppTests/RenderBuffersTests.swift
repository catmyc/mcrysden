import Metal
import simd
import XCTest
@testable import MolVisApp

/// What the renderer keeps between frames, and how finely it draws round shapes.
final class RenderBuffersTests: XCTestCase {

    // MARK: Reuse

    /// Turning, zooming and moving must not rebuild anything, whatever the size of
    /// the structure.
    func testCameraMovesReuseEveryBuffer() throws {
        let renderer = try makeRenderer(bondedCrystal())
        var camera = renderer.scene.defaultCamera()
        try draw(renderer, camera: camera)
        let before = identities(renderer.buffers)
        XCTAssertNotNil(before.atoms.buffer)
        XCTAssertNotNil(before.bonds.buffer)
        XCTAssertNotNil(before.cell.buffer)

        camera.rotation = simd_quatf(angle: 0.7, axis: SIMD3(0, 1, 0)) * camera.rotation
        camera.distance *= 0.5
        try draw(renderer, camera: camera)
        XCTAssertEqual(identities(renderer.buffers), before)

        // The controller assigns the scene again for every event.
        let scene = renderer.scene
        renderer.scene = scene
        try draw(renderer, camera: camera)
        XCTAssertEqual(identities(renderer.buffers), before)
    }

    /// A change rebuilds what depends on it and nothing else.
    func testChangesRebuildOnlyWhatDependsOnThem() throws {
        let renderer = try makeRenderer(bondedCrystal())
        let camera = renderer.scene.defaultCamera()
        func identitiesAfter(_ change: (inout MolVisApp.Scene) -> Void) throws -> Identities {
            change(&renderer.scene)
            try draw(renderer, camera: camera)
            return identities(renderer.buffers)
        }
        let start = try identitiesAfter { _ in }
        let resized = try identitiesAfter { $0.atomScale = 0.7; $0.bondRadius = 0.05; $0.lineWidth = 3 }
        XCTAssertEqual(resized, start, "sizes are uniforms")

        let selected = try identitiesAfter { $0.selectedAtoms = [1] }
        XCTAssertNotEqual(selected.colors, start.colors)
        XCTAssertEqual(selected.atoms, start.atoms)
        XCTAssertEqual(selected.bonds, start.bonds)

        let moved = try identitiesAfter { $0.atoms[0].coord.x += 0.1 }
        XCTAssertNotEqual(moved.atoms, selected.atoms)

        let hydrogenColor = try identitiesAfter { $0.elementOverrides = [14: ElementOverride(colorHex: "#FF0000")] }
        XCTAssertNotEqual(hydrogenColor.colors, moved.colors)
        XCTAssertEqual(hydrogenColor.cell, moved.cell)

        let shownBefore = try renderer.structureBuffers().shown.count
        let clipped = try identitiesAfter {
            $0.clipPlane = ClipPlane(enabled: true, h: 0, k: 0, l: 1, distance: 0.5)
        }
        XCTAssertNotEqual(clipped.atoms, hydrogenColor.atoms)
        XCTAssertLessThan(try renderer.structureBuffers().shown.count, shownBefore)
    }

    // MARK: Surfaces and planes

    /// The negative surface lies in the negative region, a colour plane has the size of
    /// its grid, and slices exist across every axis.
    func testSurfacesAndPlanesLieWhereTheirDataIs() throws {
        let count = 12, edge: Float = 6
        let axes = [SIMD3<Float>(edge, 0, 0), SIMD3<Float>(0, edge, 0), SIMD3<Float>(0, 0, edge)]
        let middle = Float(count - 1) / 2
        // Positive for large x and negative for small x.
        let values = (0..<count * count * count).map { Float($0 % count) - middle }
        let field = ScalarField(nx: count, ny: count, nz: count, origin: .zero, vec: axes, values: values,
                                minValue: -middle, maxValue: middle)
        var scene = MolVisApp.Scene()
        scene.scalarField = field
        scene.showIsoSurface = true
        scene.isoLevel = 2
        let rows = [[Float]](repeating: [0, 1, 2], count: 4)
        scene.grid2D = Grid2D(cols: 3, rows: 4, origin: SIMD3(1, 0, 0), vec: [axes[0], axes[1]], values: rows,
                              minValue: 0, maxValue: 2, ident: "")
        scene.showColorPlane = true
        let renderer = try makeRenderer(scene)
        try draw(renderer, camera: scene.defaultCamera())

        let sheets = try XCTUnwrap(renderer.buffers.isosurfaces)
        XCTAssertEqual(sheets.count, 2)
        let positions = try sheets.map { sheet -> Float in
            let buffer = try XCTUnwrap(sheet.vertices)
            return buffer.contents().load(as: MeshVertex.self).x
        }
        XCTAssertEqual(positions[0], edge * (middle + 2) / Float(count - 1), accuracy: 1e-3)
        XCTAssertEqual(positions[1], edge * (middle - 2) / Float(count - 1), accuracy: 1e-3)

        let corners = try XCTUnwrap(renderer.buffers.colorPlane?.quad?.corners)
        XCTAssertEqual(corners.first?.xyz, SIMD3(1, 0, 0))
        XCTAssertEqual(corners.last?.xyz, SIMD3(1 + edge, edge, 0))

        let cell = Cell(a: axes[0], b: axes[1], c: axes[2])
        for miller in [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 1)] {
            let plane = try XCTUnwrap(SlicePlane.fromFractional(h: miller.0, k: miller.1, l: miller.2,
                                                                distance: 0.5, cell: cell))
            XCTAssertNotNil(FieldSlice.sample(field: field, plane: plane, resolution: 16), "\(miller)")
        }
    }

    // MARK: Level of detail

    func testLevelOfDetailFollowsSizeAndTessellation() {
        let sizes: [Float] = [0.5, 2, 8, 40, 200, 2_000]
        let automatic = sizes.map { LevelOfDetail.sphere(pixelRadius: $0, tessellation: 0) }
        XCTAssertEqual(automatic, automatic.sorted())
        XCTAssertLessThanOrEqual(automatic[0], 8)
        XCTAssertGreaterThanOrEqual(automatic[4], 64)
        for (size, division) in zip(sizes.dropLast(), automatic) {
            // Distance between the circle and the polygon that straddles it.
            let error = size * (1 - cos(Float.pi / Float(division))) / 2
            XCTAssertLessThanOrEqual(error, LevelOfDetail.tolerance * 1.05, "radius \(size)")
        }
        XCTAssertGreaterThan(LevelOfDetail.sphere(pixelRadius: 200, tessellation: 48),
                             LevelOfDetail.sphere(pixelRadius: 200, tessellation: 16))
        for division in LevelOfDetail.steps {
            let shapes = [RoundMeshes.halfSphere(division: division), RoundMeshes.halfCylinder(division: division)]
            for shape in shapes {
                XCTAssertEqual(shape.indices.count % 3, 0)
                XCTAssertLessThan(Int(shape.indices.max() ?? 0), shape.vertices.count)
            }
        }
        // Undefined sizes must not trap.
        XCTAssertEqual(LevelOfDetail.sphere(pixelRadius: .nan, tessellation: 0), LevelOfDetail.steps[0])
    }

    func testClustersHoldEveryAtomAndBondOnce() throws {
        let side = 26
        var scene = MolVisApp.Scene()
        for index in 0..<(side * side * side) {
            let place = SIMD3<Float>(Float(index % side), Float(index / side % side), Float(index / side / side))
            scene.atoms.append(Atom(coord: place * 1.5, atomicNumber: 14, label: "Si"))
        }
        scene.bonds = (0..<side * side * side).filter { $0 % side != side - 1 }.map { Bond(i: $0, j: $0 + 1) }
        let renderer = try makeRenderer(scene)
        let structure = try renderer.structureBuffers()
        XCTAssertGreaterThan(structure.clusters.count, 8)
        XCTAssertEqual(Set(structure.shown.map(\.atom)).count, scene.atoms.count)
        XCTAssertEqual(structure.clusters.flatMap { Array($0.atoms) }, Array(0..<scene.atoms.count))
        XCTAssertEqual(structure.clusters.flatMap { Array($0.bonds) }, Array(0..<scene.bonds.count))
        for cluster in structure.clusters {
            for index in cluster.atoms {
                let place = structure.shown[index].position
                XCTAssertLessThanOrEqual(simd_distance(place, cluster.center), cluster.radius + 1e-3)
            }
        }
    }

    // MARK: Helpers

    /// Holds the buffer, so that its address is not used again for a new one.
    private struct Identity: Equatable {
        let buffer: MTLBuffer?
        static func == (left: Identity, right: Identity) -> Bool { left.buffer === right.buffer }
    }

    private struct Identities: Equatable {
        var atoms, bonds, colors, cell: Identity
    }

    private func identities(_ buffers: SceneBuffers) -> Identities {
        Identities(atoms: Identity(buffer: buffers.structure?.atoms), bonds: Identity(buffer: buffers.structure?.bonds),
                   colors: Identity(buffer: buffers.atomColors), cell: Identity(buffer: buffers.cell?.lines.points))
    }

    /// Eight silicon atoms with bonds inside one cell.
    private func bondedCrystal() -> MolVisApp.Scene {
        let edge: Float = 5.43
        var scene = MolVisApp.Scene()
        scene.cell = Cell(a: SIMD3(edge, 0, 0), b: SIMD3(0, edge, 0), c: SIMD3(0, 0, edge))
        scene.isCrystal = true
        scene.periodicDim = 3
        let places = [SIMD3<Float>(0, 0, 0), SIMD3(0.5, 0.5, 0), SIMD3(0.5, 0, 0.5), SIMD3(0, 0.5, 0.5),
                      SIMD3(0.25, 0.25, 0.25), SIMD3(0.75, 0.75, 0.25), SIMD3(0.75, 0.25, 0.75), SIMD3(0.25, 0.75, 0.75)]
        scene.atoms = places.map { Atom(coord: $0 * edge, atomicNumber: 14, label: "Si") }
        scene.bonds = [Bond(i: 0, j: 4), Bond(i: 1, j: 4), Bond(i: 2, j: 4),
                       Bond(i: 3, j: 4)]
        return scene
    }

    private func makeRenderer(_ scene: MolVisApp.Scene) throws -> Renderer {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal not available") }
        let renderer = try Renderer(device: device)
        renderer.scene = scene
        return renderer
    }

    private func draw(_ renderer: Renderer, camera: Camera) throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 64, height: 64,
                                                                  mipmapped: false)
        descriptor.usage = .renderTarget
        let target = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
        let commands = try XCTUnwrap(renderer.commandQueue.makeCommandBuffer())
        let viewport = MTLViewport(originX: 0, originY: 0, width: 64, height: 64, znear: 0, zfar: 1)
        XCTAssertTrue(renderer.encode(to: commands, target: target, viewport: viewport, camera: camera))
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertEqual(commands.status, .completed)
    }
}
