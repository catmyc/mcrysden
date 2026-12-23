import Metal
import simd
import XCTest
@testable import MolVisApp

/// Triangles of isosurfaces and of the molecular surface.
final class SurfaceMeshTests: XCTestCase {
    func testWaterHasAClosedSurface() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/h2o.xyz")
        var scene = MolVisApp.Scene(loaded: try Parser.load(file))
        let probe = scene.molecularSurfaceSettings.probeRadius
        let mesh = try MolecularSurface.mesh(atoms: scene.atoms, probeRadius: probe, color: .one)
        assertClosed(mesh)
        for vertex in corners(of: mesh) {
            let depths = scene.atoms.map { atom in
                ElementTable.vdwRadius(atom.atomicNumber) + probe - simd_distance(vertex.position, atom.coord)
            }
            let nearest = try XCTUnwrap(depths.indices.max { depths[$0] < depths[$1] })
            XCTAssertEqual(depths[nearest], 0, accuracy: 0.02)
            XCTAssertGreaterThan(simd_dot(vertex.normal, vertex.position - scene.atoms[nearest].coord), 0)
        }

        // It reaches the picture, and one that cannot be made is reported.
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal not available") }
        let renderer = try Renderer(device: device)
        scene.molecularSurfaceSettings.enabled = true
        renderer.scene = scene
        XCTAssertTrue(try draw(renderer))
        XCTAssertEqual(renderer.buffers.molecularSurface?.vertexCount, mesh.triangleCount * 3)
        scene.atoms[0].coord.x = 1e7
        renderer.scene = scene
        XCTAssertFalse(try draw(renderer))
        XCTAssertNotNil(renderer.problem)
        scene.atoms = []
        renderer.scene = scene
        XCTAssertTrue(try draw(renderer))
        XCTAssertNil(renderer.problem)
    }

    /// A ball on a skewed grid, once as a peak and once as a pit of the field.
    func testIsosurfaceOfABall() throws {
        let axes = [SIMD3<Float>(6, 0, 0), SIMD3<Float>(1, 6, 0), SIMD3<Float>(0, 1, 7)]
        let origin = -(axes[0] + axes[1] + axes[2]) / 2
        for sign in [Float(1), -1] {
            var field = ScalarField(nx: 31, ny: 29, nz: 33, origin: origin, vec: axes, values: [], minValue: 0, maxValue: 1)
            var values: [Float] = []
            for z in 0..<33 { for y in 0..<29 { for x in 0..<31 {
                values.append(sign * (3 - simd_length(field.worldPosition(x, y, z))))
            } } }
            field = ScalarField(nx: 31, ny: 29, nz: 33, origin: origin, vec: axes, values: values, minValue: -5, maxValue: 3)
            let mesh = IsoMesh(field: field, isoLevel: 1, sign: sign)
            assertClosed(mesh)
            for vertex in corners(of: mesh) {
                XCTAssertEqual(simd_length(vertex.position), 2, accuracy: 0.02)
                XCTAssertGreaterThan(simd_dot(vertex.normal, simd_normalize(vertex.position)), 0.99)
            }
            XCTAssertEqual(IsoMesh(field: field, isoLevel: 4, sign: sign).triangleCount, 0)
        }
        let damaged = ScalarField(nx: 30, ny: 29, nz: 33, origin: origin, vec: axes, values: [1, 2], minValue: 1, maxValue: 2)
        XCTAssertEqual(IsoMesh(field: damaged, isoLevel: 1.5).triangleCount, 0)
    }

    // MARK: Helpers

    private struct Corner { let position, normal: SIMD3<Float> }

    private func corners(of mesh: IsoMesh) -> [Corner] {
        stride(from: 0, to: mesh.vertices.count, by: 9).map { start in
            let numbers = mesh.vertices[start..<start + 6].map { $0 }
            return Corner(position: SIMD3(numbers[0], numbers[1], numbers[2]), normal: SIMD3(numbers[3], numbers[4], numbers[5]))
        }
    }

    /// In a closed surface every edge has a triangle on both sides, and they run along
    /// it in opposite directions.
    private func assertClosed(_ mesh: IsoMesh, file: StaticString = #filePath, line: UInt = #line) {
        let points = corners(of: mesh).map(\.position)
        XCTAssertGreaterThan(points.count, 300, file: file, line: line)
        var balance: [[SIMD3<Float>]: Int] = [:]
        for start in stride(from: 0, to: points.count, by: 3) {
            for side in 0..<3 {
                let from = points[start + side], to = points[start + (side + 1) % 3]
                balance[[from, to], default: 0] += 1
                balance[[to, from], default: 0] -= 1
            }
        }
        XCTAssertTrue(balance.values.allSatisfy { $0 == 0 }, "The surface has holes.", file: file, line: line)
    }

    private func draw(_ renderer: Renderer) throws -> Bool {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 32, height: 32,
                                                                  mipmapped: false)
        descriptor.usage = .renderTarget
        let target = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
        let commands = try XCTUnwrap(renderer.commandQueue.makeCommandBuffer())
        defer { commands.commit() }
        return renderer.encode(to: commands, target: target,
                               viewport: MTLViewport(originX: 0, originY: 0, width: 32, height: 32, znear: 0, zfar: 1),
                               camera: renderer.scene.defaultCamera())
    }
}
