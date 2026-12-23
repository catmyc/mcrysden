import Metal
import simd
import XCTest
@testable import MolVisApp

/// Atoms, bonds and the frame that a crystal shows on the borders of its cell.
final class BoundaryImagesTests: XCTestCase {
    private let edge: Float = 4

    func testUnitCellShowsEverythingInTheClosedBox() throws {
        // A corner, a face, an edge, the inside, and atoms outside or almost on a face.
        var scene = crystal([[0, 0, 0], [0.5, 0.5, 0], [0.5, 0, 0], [0.4, 0.5, 0.6], [-0.25, 0.5, 0.5],
                             [0.9996, 0.5, 0.5]])
        let shown = scene.displayedAtoms()
        XCTAssertEqual((0..<6).map { atom in shown.filter { $0.atom == atom }.count }, [8, 2, 4, 1, 1, 2])
        XCTAssertEqual(shown.map(\.atom), shown.map(\.atom).sorted(), "copies of an atom are neighbors in the list")
        for item in shown {
            let vector = item.position - scene.atoms[item.atom].coord
            XCTAssertLessThan(simd_distance(vector, SIMD3<Float>(item.image) * edge), 1e-4)
            XCTAssertTrue(all(item.position .> -0.01) && all(item.position .< edge + 0.01))
        }
        let outside = try XCTUnwrap(shown.first { $0.atom == 4 })
        XCTAssertEqual(outside.image, SIMD3(1, 0, 0))
        XCTAssertEqual(shown.first { $0.atom == 5 }?.position, scene.atoms[5].coord, "the own place comes first")
        XCTAssertEqual(scene.atoms.count, 6)

        scene.repetitionMode = .asymmetricUnit
        XCTAssertEqual(scene.displayedAtoms().map(\.position), scene.atoms.map(\.coord))
        // Molecules have no lattice, even inside a box.
        scene.repetitionMode = .unitCell
        scene.isCrystal = false
        XCTAssertEqual(scene.displayedAtoms().count, 6)
    }

    func testCopiesRespectPeriodicityAndPlanes() {
        var scene = crystal([[0, 0, 0]])
        scene.periodicDim = 2
        XCTAssertEqual(scene.displayedAtoms().count, 4)
        scene.periodicDim = 1
        XCTAssertEqual(scene.displayedAtoms().count, 2)
        scene.periodicDim = 3
        XCTAssertEqual(scene.widenSuperCell(SuperCell(n1: 2, n2: 1, n3: 1)).displayedAtoms().count, 12)

        scene.clipPlane = ClipPlane(enabled: true, h: 0, k: 0, l: 1, distance: 0.5)
        XCTAssertEqual(scene.displayedAtoms().map(\.position.z), [edge, edge, edge, edge])
        scene.clipPlane = nil
        let slab = Slab(planeA: Plane(h: 0, k: 0, l: 1, distance: -0.1), planeB: Plane(h: 0, k: 0, l: 1, distance: 0.5))
        XCTAssertEqual(scene.applySlab(slab).displayedAtoms().map(\.position.z), [0, 0, 0, 0])

        // Damaged input is shown as far as possible and never traps.
        let cell = scene.cell
        scene.cell = Cell(a: .zero, b: .zero, c: .zero)
        XCTAssertEqual(scene.displayedAtoms().count, 1)
        scene.cell = cell
        scene.atoms = [SIMD3<Float>(.nan, 0, 0), SIMD3(1e30, 0, 0)].map { Atom(coord: $0, atomicNumber: 6, label: "C") }
        XCTAssertEqual(scene.displayedAtoms().map(\.atom), [1])
    }

    /// Rock salt with eight atoms per cell shows 27 atoms, and every pair of nearest
    /// neighbors among them is bonded: 2 x 9 bonds along each axis.
    func testBondsReachTheBoundaryCopies() throws {
        let sodium: [SIMD3<Float>] = [[0, 0, 0], [0.5, 0.5, 0], [0.5, 0, 0.5], [0, 0.5, 0.5]]
        let chlorine: [SIMD3<Float>] = [[0.5, 0, 0], [0, 0.5, 0], [0, 0, 0.5], [0.5, 0.5, 0.5]]
        let length: Float = 5.64
        var scene = crystal(sodium + chlorine, edge: length)
        for index in 0..<4 { scene.atoms[index].atomicNumber = 11 }
        for index in 4..<8 { scene.atoms[index].atomicNumber = 17 }
        scene.baseAtoms = scene.atoms
        scene = scene.withBondFactor(1.2)
        let shown = scene.displayedAtoms()
        let bonds = scene.displayedBonds(between: shown)
        XCTAssertEqual(shown.count, 27)
        XCTAssertEqual(bonds.count, 54)
        XCTAssertEqual(Set(bonds).count, 54, "no bond twice")
        for bond in bonds {
            XCTAssertEqual(simd_distance(shown[bond.first].position, shown[bond.second].position), length / 2,
                           accuracy: 1e-4)
        }
        XCTAssertEqual(scene.bondVectors().map(\.count), [Int](repeating: 6, count: 8))

        // An atom bonded only to its own copies.
        var single = crystal([[0, 0, 0]])   // caesium
        single.atoms[0].atomicNumber = 55
        XCTAssertEqual(single.displayedBonds(between: single.displayedAtoms()).count, 12)

        // The renderer draws exactly this.
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal not available") }
        let renderer = try Renderer(device: device)
        renderer.scene = scene
        XCTAssertEqual(try renderer.structureBuffers().shown.count, 27)
        XCTAssertEqual(try renderer.structureBuffers().bondCount, 54)
    }

    /// The search for further images may only be skipped for boxes of more than twice
    /// the longest bond.
    func testNoElementHasALargerBondRadius() {
        let length = 2 * Scene.largestBondRadius
        for number in 1...118 {
            let atoms = [SIMD3<Float>.zero, SIMD3(length, 0, 0)].map { Atom(coord: $0, atomicNumber: number, label: "X") }
            XCTAssertEqual(Scene.rebond(atoms, cell: nil, isCrystal: false, periodicDim: 0, factor: 1), [], "\(number)")
        }
    }

    func testFrameStartsAtTheLatticeOrigin() throws {
        var scene = crystal([[0.25, 0.25, 0.25], [0.25, 0.25, 0.5]])
        scene.superCell = SuperCell(n1: 2, n2: 1, n3: 1)
        let box = try XCTUnwrap(scene.cellBox)
        XCTAssertEqual(box.corners.count, 8)
        XCTAssertEqual(box.center, SIMD3(edge, edge / 2, edge / 2))
        // Four lines along the long axis, and six along each of the others.
        XCTAssertEqual(box.segments().count / 2, 4 + 6 + 6)
        XCTAssertEqual(box.segments(limit: 15).count / 2, 12, "only the outer edges")

        // A slab has a flat frame at the height of its atoms, a polymer a line.
        scene.superCell = SuperCell()
        scene.periodicDim = 2
        let flat = try XCTUnwrap(scene.cellBox).segments()
        XCTAssertEqual(flat.count / 2, 4)
        XCTAssertTrue(flat.allSatisfy { abs($0.z - edge / 4) < 1e-4 })
        scene.periodicDim = 1
        XCTAssertEqual(try XCTUnwrap(scene.cellBox).segments().count / 2, 1)
        scene.cell = nil
        XCTAssertNil(scene.cellBox)
    }

    /// The vector files show the same atoms and the same frame, and a k-path only
    /// together with the Brillouin zone.
    func testVectorExportShowsTheCopies() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal not available") }
        var scene = crystal([[0, 0, 0]])
        scene.showAxes = false
        scene.showCellFrame = true
        scene.elementOverrides = [6: ElementOverride(colorHex: "#FF0000")]
        scene.lighting.ambient = 1
        scene.lighting.diffuse = 0
        scene.lighting.specular = 0
        scene.kPathPoints = [KPoint(.zero, "G"), KPoint(SIMD3(0.5, 0, 0), "X")]
        var camera = Camera()
        camera.center = SIMD3(repeating: edge / 2)
        camera.distance = 12
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("copies-\(UUID().uuidString).svg")
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try TrueVectorExporter.export(scene: scene, camera: camera, to: url,
                                                  size: CGSize(width: 128, height: 128))
        let picture = try Picture(image, camera: camera)
        for item in scene.displayedAtoms() {
            XCTAssertEqual(picture.color(at: item.position), SIMD3(1, 0, 0), "\(item.image)")
        }
        let file = try String(contentsOf: url, encoding: .utf8)
        let frame = file.components(separatedBy: "\n").filter { $0.contains("#bfbfbf") }.joined()
        // The front edges hide the back ones, and the others are seen from their ends.
        XCTAssertEqual(frame.components(separatedBy: "M ").count - 1, 4)
        XCTAssertFalse(file.contains("#ff8c1a"))
        scene.showBrillouinZone = true
        _ = try TrueVectorExporter.export(scene: scene, camera: camera, to: url, size: CGSize(width: 128, height: 128))
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("#ff8c1a"))
    }

    // MARK: Helpers

    /// Carbon atoms at fractions of a cubic cell.
    private func crystal(_ fractions: [SIMD3<Float>], edge: Float = 4) -> MolVisApp.Scene {
        var scene = MolVisApp.Scene()
        scene.cell = Cell(a: SIMD3(edge, 0, 0), b: SIMD3(0, edge, 0), c: SIMD3(0, 0, edge))
        scene.isCrystal = true
        scene.periodicDim = 3
        scene.atoms = fractions.map { Atom(coord: $0 * edge, atomicNumber: 6, label: "C") }
        return scene
    }
}
