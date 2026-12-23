import Foundation
import simd
import XCTest
@testable import MolVisApp

/// The bond search skips pairs by sorting atoms into bins. These tests hold it to
/// the plain rule, and check that no structure loses its bonds without a reason.
final class BondSearchTests: XCTestCase {

    private func fixture(_ name: String) -> URL {
        URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name)")
    }

    /// XCrySDen's covalent radii for the elements used below, times 1.05.
    private static let scaledRadius: [Int: Float] = [
        1: 1.05 * 0.38, 6: 1.05 * 0.77, 8: 1.05 * 0.73, 14: 1.05 * 1.11, 55: 1.05 * 2.60,
    ]

    /// The rule without any shortcut: look at every pair and at every lattice
    /// image that can be close enough.
    private func bondsByBruteForce(_ atoms: [Atom], cell: Cell?, periodicDim: Int,
                                   factor: Float) -> [Bond] {
        let vectors: [SIMD3<Double>] = cell.map { [$0.a.double, $0.b.double, $0.c.double] } ?? []
        let periodic = Array(vectors.prefix(periodicDim))
        var bonds: [Bond] = []
        for i in atoms.indices {
            for j in atoms.indices where j > i {
                guard let ri = Self.scaledRadius[atoms[i].atomicNumber],
                      let rj = Self.scaledRadius[atoms[j].atomicNumber] else { continue }
                let cutoff = (Double(ri) + Double(rj)) * Double(factor / 1.05)
                let offset: SIMD3<Double> = atoms[i].coord.double - atoms[j].coord.double
                let images = closeImages(of: offset, periodic: periodic, cutoff: cutoff)
                if images.contains(where: { $0.distance < 0.05 }) && !periodic.isEmpty { continue }
                if length(offset) <= cutoff {
                    bonds.append(Bond(i: i, j: j))
                } else if let closest = images.min(by: { $0.distance < $1.distance }) {
                    bonds.append(Bond(i: i, j: j, image: closest.image))
                }
            }
        }
        return bonds
    }

    private func closeImages(of offset: SIMD3<Double>, periodic: [SIMD3<Double>],
                             cutoff: Double) -> [(image: SIMD3<Int64>, distance: Double)] {
        guard !periodic.isEmpty else { return [] }
        // Unit vectors at right angles complete the basis of a polymer or slab.
        var basis = periodic
        if basis.count == 1 {
            let helper = abs(basis[0].x) < abs(basis[0].y) ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
            basis.append(normalize(cross(basis[0], helper)))
        }
        if basis.count == 2 { basis.append(normalize(cross(basis[0], basis[1]))) }
        let inverse = simd_double3x3(columns: (basis[0], basis[1], basis[2])).inverse
        let center = inverse * offset
        let rows = inverse.transpose
        let range: [ClosedRange<Int64>] = (0..<3).map { axis in
            guard axis < periodic.count else { return 0...0 }
            let reach = cutoff * length(rows[axis]) + 0.5
            return Int64((center[axis] - reach).rounded(.down))...Int64((center[axis] + reach).rounded(.up))
        }
        var found: [(image: SIMD3<Int64>, distance: Double)] = []
        for n2 in range[2] {
            for n1 in range[1] {
                for n0 in range[0] {
                    var rest: SIMD3<Double> = offset - Double(n0) * basis[0]
                    rest -= Double(n1) * basis[1]
                    rest -= Double(n2) * basis[2]
                    let distance = length(rest)
                    if distance <= cutoff { found.append((SIMD3(n0, n1, n2), distance)) }
                }
            }
        }
        return found
    }

    func testBondsMatchTheRuleForEveryKindOfCell() {
        var random = SplitMix(state: 20_261_223)
        let elements = [1, 6, 8, 14, 55, 0]
        var periodicBonds = 0
        for round in 0..<60 {
            let dim = round % 4
            // Every third cell is smaller than a bond; the others hold several bins.
            let size: Float = round % 3 == 0 ? random.next(1.2, 3.0) : random.next(7, 14)
            var cell = Cell(a: SIMD3(size, 0, 0), b: SIMD3(0, size * 1.1, 0), c: SIMD3(0, 0, size * 0.9))
            if round % 2 == 0 {
                cell.b += random.next(-1.5, 1.5) * cell.a
                cell.c += random.next(-0.8, 0.8) * cell.a + random.next(-0.8, 0.8) * cell.b
            }
            let count = size < 4 ? 6 : 30
            let atoms: [Atom] = (0..<count).map { index in
                let fraction = SIMD3<Float>(random.next(0, 1), random.next(0, 1), random.next(0, 1))
                var coord: SIMD3<Float> = fraction.x * cell.a
                coord += fraction.y * cell.b
                coord += fraction.z * cell.c
                // Some atoms are written far outside the cell.
                if dim > 0, index % 7 == 0 { coord += Float(Int(random.next(-20, 20))) * cell.a }
                return Atom(coord: coord, atomicNumber: elements[(index + round) % elements.count], label: "")
            }
            let factor: Float = round % 5 == 0 ? 1.05 : random.next(0.8, 1.5)
            let expected = bondsByBruteForce(atoms, cell: dim > 0 ? cell : nil, periodicDim: dim, factor: factor)
            let found = Scene.findBonds(atoms, cell: dim > 0 ? cell : nil, isCrystal: dim > 0,
                                        periodicDim: dim, factor: factor)
            XCTAssertNil(found.problem)
            XCTAssertEqual(found.bonds, expected, "round \(round), \(dim) periodic directions")
            periodicBonds += expected.filter { $0.image != .zero }.count
        }
        XCTAssertGreaterThan(periodicBonds, 300, "the test must exercise periodic images")
    }

    func testLargeStructureKeepsItsBonds() {
        // Silicon has four bonds per atom. Above 8,000 atoms there used to be none.
        let sites: [SIMD3<Float>] = [
            SIMD3(0, 0, 0), SIMD3(0, 2, 2), SIMD3(2, 0, 2), SIMD3(2, 2, 0),
            SIMD3(1, 1, 1), SIMD3(1, 3, 3), SIMD3(3, 1, 3), SIMD3(3, 3, 1),
        ]
        let a: Float = 5.431
        var silicon = Scene()
        silicon.atoms = sites.map { Atom(coord: $0 * (a / 4), atomicNumber: 14, label: "Si") }
        silicon.cell = Cell(a: SIMD3(a, 0, 0), b: SIMD3(0, a, 0), c: SIMD3(0, 0, a))
        silicon.isCrystal = true
        silicon.bondFactor = 1.10

        let large = silicon.widenSuperCell(SuperCell(n1: 12, n2: 12, n3: 12))
        XCTAssertEqual(large.atoms.count, 13_824)
        XCTAssertEqual(large.bonds.count, 27_648)
        XCTAssertNil(large.bondProblem)
    }

    func testReachingALimitIsReported() throws {
        // 200 hydrogen atoms within half an Angstrom of each other.
        let crowded: [Atom] = (0..<200).map { index in
            Atom(coord: SIMD3(Float(index) * 0.002, 0, 0), atomicNumber: 1, label: "H")
        }
        let search = Scene.findBonds(crowded, cell: nil, isCrystal: false, periodicDim: 0, factor: 1.05)
        XCTAssertTrue(search.bonds.isEmpty)
        XCTAssertEqual(search.problem, "Bonds are not shown: one atom would have more than 128 bonds.")

        // The reason reaches the scene of an opened file, and goes away with its cause.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcrysden-test-\(UUID().uuidString).xyz")
        defer { try? FileManager.default.removeItem(at: url) }
        let lines = crowded.map { "H \($0.coord.x) 0 0" }
        try "200\ncrowded\n\(lines.joined(separator: "\n"))\n".write(to: url, atomically: true, encoding: .utf8)
        var scene = try Scene(loaded: Parser.load(url))
        XCTAssertEqual(scene.bondProblem, search.problem)
        scene.baseAtoms = Array(crowded.prefix(2))
        XCTAssertNil(scene.withBondFactor(1.05).bondProblem)
    }

    func testEveryFormatWithAtomsGetsBonds() throws {
        // These readers are written in Swift and used to leave the bonds out.
        for (name, format) in [("N2O.cube", nil), ("orca.orca", nil), ("crystal_rutile.r1", nil)] as [(String, ParseFormat?)] {
            let loaded = try Parser.load(fixture(name), as: format)
            XCTAssertFalse(loaded.bonds.isEmpty, "\(name) must have bonds")
        }
    }
}

/// Small repeatable random numbers, the same on every platform.
private struct SplitMix {
    var state: UInt64

    mutating func next(_ low: Float, _ high: Float) -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        let unit = Float(z >> 40) / Float(1 << 24)
        return low + (high - low) * unit
    }
}
