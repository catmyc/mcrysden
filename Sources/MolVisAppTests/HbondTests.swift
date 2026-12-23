import XCTest
import simd
@testable import MolVisApp

/// Hydrogen bonds, and readouts that must follow the atoms or the field they were worked out from.
final class HbondTests: XCTestCase {
    typealias Scene = MolVisApp.Scene

    /// Random water molecules in a skewed cell. `wrapped` moves every atom into the cell by itself, so
    /// that many molecules are split across a boundary.
    private func water(_ molecules: Int, periodicDim: Int, wrapped: Bool) -> Scene {
        var seed: UInt64 = 42
        func random() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(seed >> 40) / Float(1 << 24)
        }
        let side = Float(cbrt(Double(molecules) * 30))
        let cell = Cell(a: SIMD3(side, 0, 0), b: SIMD3(side * 0.3, side, 0), c: SIMD3(0, side * 0.2, side))
        var scene = Scene()
        scene.cell = cell
        scene.isCrystal = periodicDim > 0
        scene.periodicDim = periodicDim
        for _ in 0..<molecules {
            let oxygen = cell.cartesian(SIMD3(random(), random(), random()))
            let angle = random() * 6.28
            let first = SIMD3<Float>(cos(angle), sin(angle), 0) * 0.96
            let second = SIMD3<Float>(cos(angle + 1.82), sin(angle + 1.82), 0) * 0.96
            for (offset, z) in [(SIMD3<Float>.zero, 8), (first, 1), (second, 1)] {
                var position = oxygen + offset
                if wrapped, var fraction = scene.fractionalCoord(position) {
                    for axis in 0..<periodicDim { fraction[axis] -= floor(fraction[axis]) }
                    position = cell.cartesian(fraction)
                }
                scene.atoms.append(Atom(coord: position, atomicNumber: z, label: ""))
            }
        }
        scene.baseAtoms = scene.atoms
        scene.hbondSettings = HbondSettings(enabled: true, maxDistance: 2.6, minAngleDegrees: 110)
        return scene
    }

    /// Checks every donor, hydrogen and acceptor, and every image of them in the neighbouring cells.
    private func everyBond(in scene: Scene) -> Set<[Int]> {
        guard let cell = scene.cell else { return [] }
        var shifts: [SIMD3<Float>] = []
        let steps = (0..<3).map { axis in axis < scene.periodicDim ? [-1, 0, 1] : [0] }
        for x in steps[0] {
            for y in steps[1] {
                for z in steps[2] { shifts.append(cell.cartesian(SIMD3(Float(x), Float(y), Float(z)))) }
            }
        }
        func nearest(from a: SIMD3<Float>, to b: SIMD3<Float>) -> SIMD3<Float> {
            shifts.map { b + $0 - a }.min { length($0) < length($1) } ?? b - a
        }
        let atoms = scene.atoms
        let oxygens = atoms.indices.filter { atoms[$0].atomicNumber == 8 }
        let hydrogens = atoms.indices.filter { atoms[$0].atomicNumber == 1 }
        let bond = ElementTable.covalentRadius(8) + ElementTable.covalentRadius(1) + 0.4
        var found: Set<[Int]> = []
        for donor in oxygens {
            for hydrogen in hydrogens {
                let toDonor = nearest(from: atoms[hydrogen].coord, to: atoms[donor].coord)
                guard length(toDonor) < bond else { continue }
                for acceptor in oxygens where acceptor != donor {
                    let toAcceptor = nearest(from: atoms[hydrogen].coord, to: atoms[acceptor].coord)
                    let distance = length(toAcceptor)
                    guard distance < scene.hbondSettings.maxDistance else { continue }
                    let cosine = dot(toDonor, toAcceptor) / (length(toDonor) * distance)
                    if acos(max(-1, min(1, cosine))) * 180 / .pi >= scene.hbondSettings.minAngleDegrees {
                        found.insert([donor, hydrogen, acceptor])
                    }
                }
            }
        }
        return found
    }

    /// The search used to miss bonds whose ends lie two boxes apart, bonds near the edge of a cell
    /// that repeats in fewer than three directions, and donors on the other side of a boundary.
    func testFindsEveryBondOfAnExhaustiveSearch() {
        for (periodicDim, wrapped) in [(3, false), (3, true), (2, false), (2, true), (0, false)] {
            let scene = water(120, periodicDim: periodicDim, wrapped: wrapped)
            let expected = everyBond(in: scene)
            let pairs = HbondAnalysis.detect(scene: scene)
            XCTAssertGreaterThan(expected.count, 20)
            XCTAssertEqual(Set(pairs.map { [$0.donor, $0.hydrogen, $0.acceptor] }), expected,
                           "\(periodicDim) periodic directions, wrapped: \(wrapped)")
            XCTAssertEqual(pairs.count, expected.count, "each bond once")
        }
        // Every copy in a supercell has the same bonds, no more.
        let single = water(120, periodicDim: 3, wrapped: true)
        let double = single.widenSuperCell(SuperCell(n1: 2, n2: 1, n3: 1))
        XCTAssertEqual(HbondAnalysis.detect(scene: double).count, 2 * HbondAnalysis.detect(scene: single).count)
    }

    /// Integrals over a constant and a linear field are known exactly. The whole field used to be
    /// integrated over the box around it, which is four times as large for a primitive fcc cell.
    func testFieldIntegralsCoverTheFieldAndNothingElse() throws {
        func field(_ axes: [SIMD3<Float>], _ value: (SIMD3<Float>) -> Float) -> ScalarField {
            var values: [Float] = []
            for z in 0..<9 { for y in 0..<9 { for x in 0..<9 {
                let place = SIMD3<Float>(Float(x), Float(y), Float(z)) / 8
                values.append(value(axes[0] * place.x + axes[1] * place.y + axes[2] * place.z))
            } } }
            return ScalarField(nx: 9, ny: 9, nz: 9, origin: .zero, vec: axes, values: values,
                               minValue: values.min() ?? 0, maxValue: values.max() ?? 0)
        }
        let fcc: [SIMD3<Float>] = [SIMD3(0, 2, 2), SIMD3(2, 0, 2), SIMD3(2, 2, 0)]
        let whole = try XCTUnwrap(RegionIntegration.integrateAll(field: field(fcc) { _ in 0.5 }))
        XCTAssertEqual(whole.volume, 16, accuracy: 1e-3)
        XCTAssertEqual(whole.integral, 8, accuracy: 1e-3)

        let cube = field([SIMD3(4, 0, 0), SIMD3(0, 4, 0), SIMD3(0, 0, 4)]) { $0.x }
        XCTAssertEqual(try XCTUnwrap(RegionIntegration.integrateAll(field: cube)).integral, 128, accuracy: 0.05)
        var region = IntegrationRegion(shape: .box, center: SIMD3(1, 2, 2), halfExtents: SIMD3(1, 1, 1), radius: 1)
        let inside = try XCTUnwrap(RegionIntegration.integrate(field: cube, region: region))
        XCTAssertEqual(inside.integral, 8, accuracy: 0.02, "mean 1 in a volume of 8")
        region.center.x = 0
        let half = try XCTUnwrap(RegionIntegration.integrate(field: cube, region: region))
        XCTAssertEqual(half.volume, 4, accuracy: 0.01, "half of the region lies outside")
        XCTAssertEqual(half.integral, 2, accuracy: 0.02)
        region.shape = .sphere
        region.center = SIMD3(2, 2, 2)
        XCTAssertEqual(try XCTUnwrap(RegionIntegration.integrate(field: cube, region: region)).integral,
                       2 * 4 / 3 * .pi, accuracy: 0.05)
        region.center = SIMD3(-3, 2, 2)
        XCTAssertNil(RegionIntegration.integrate(field: cube, region: region))
    }

    /// Bonds refer to atoms by number, so they must be found again after any change of the atoms.
    func testBondsAndIntegralsFollowTheScene() throws {
        let controller = MainWindowController(scene: water(30, periodicDim: 3, wrapped: false), showWindow: false)
        controller.state.hbondSettings = HbondSettings(enabled: true, maxDistance: 3, minAngleDegrees: 110)
        XCTAssertFalse(controller.scene.hbondPairs.isEmpty)
        XCTAssertEqual(controller.scene.hbondPairs, HbondAnalysis.detect(scene: controller.scene))
        controller.scene.selectedAtoms = [0]
        XCTAssertTrue(controller.removeSelectedAtoms())
        func assertCurrent(_ change: String) {
            XCTAssertEqual(controller.scene.hbondPairs, HbondAnalysis.detect(scene: controller.scene), change)
        }
        assertCurrent("after removing an atom")
        controller.state.atomScale = 0.9
        controller.undoCoordinateEdit()
        XCTAssertEqual(controller.scene.atoms.count, 90)
        XCTAssertEqual(controller.scene.atomScale, 0.9, "undoing an edit keeps the look chosen since then")
        assertCurrent("after undoing that")
        controller.state.slabB_dist = 1
        controller.state.slabEnabled = true
        let distance = controller.camera.distance
        controller.adjustSlabPlaneA(by: 0.3)
        XCTAssertLessThan(controller.scene.atoms.count, 80)
        XCTAssertEqual(controller.camera.distance, distance, "dragging a plane keeps the view")
        assertCurrent("after dragging a slab plane")
        controller.state.hbondSettings.enabled = false
        XCTAssertTrue(controller.scene.hbondPairs.isEmpty)

        func field(_ value: Float) -> ScalarField {
            let axes: [SIMD3<Float>] = [SIMD3(4, 0, 0), SIMD3(0, 4, 0), SIMD3(0, 0, 4)]
            return ScalarField(nx: 5, ny: 5, nz: 5, origin: .zero, vec: axes,
                               values: Array(repeating: value, count: 125), minValue: value, maxValue: value)
        }
        func waitForIntegral(_ summary: String?) {
            let end = Date(timeIntervalSinceNow: 10)
            while controller.state.regionResultSummary != summary, Date() < end {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
            }
            XCTAssertEqual(controller.state.regionResultSummary, summary)
        }
        controller.scene.scalarField = field(1)
        controller.state.regionCenter = SIMD3(2, 2, 2)
        controller.state.regionHalfExtents = SIMD3(1, 1, 1)
        controller.computeWholeFieldIntegration()
        XCTAssertFalse(controller.state.regionWholeFieldSummary.isEmpty)
        let region = IntegrationRegion(shape: .box, center: SIMD3(2, 2, 2), halfExtents: SIMD3(1, 1, 1), radius: 2)
        waitForIntegral(RegionIntegration.integrate(field: field(1), region: region)?.summary)

        // Another field, as after opening a file or choosing another orbital.
        controller.scene.scalarField = field(3)
        controller.state.onChange?()
        XCTAssertEqual(controller.state.regionWholeFieldSummary, "", "belongs to the previous field")
        waitForIntegral(RegionIntegration.integrate(field: field(3), region: region)?.summary)
    }
}
