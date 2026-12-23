import XCTest
import simd
@testable import MolVisApp

/// A file must give the structure that it stands for: composition, cell and the
/// distances to the nearest neighbours, as known from the chemistry.
final class StructureFormatTests: XCTestCase {
    /// `neighbours` maps an element to the number of its nearest neighbours and their mean distance in Å.
    private struct Known {
        var formula: String
        var lengths: SIMD3<Float>
        var neighbours: [String: (count: Int, distance: Float)]
    }

    private func fixture(_ name: String) -> URL {
        URL(fileURLWithPath: #file).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name)")
    }

    private func load(_ text: String, as fileExtension: String) throws -> LoadedScene {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("structure-\(UUID().uuidString).\(fileExtension)")
        try text.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        return try Parser.load(url)
    }

    private func formula(_ loaded: LoadedScene) -> String {
        let counts = Dictionary(loaded.atoms.map { ($0.atomicNumber, 1) }, uniquingKeysWith: +)
        return StructureSummary.formula(counts: counts, isMolecule: loaded.cell == nil)
    }

    /// Sorted distances from an atom to the others and to all periodic images nearby.
    private func distances(from atom: Atom, in loaded: LoadedScene) -> [Float] {
        let cell = loaded.cell ?? Cell(a: .zero, b: .zero, c: .zero)
        let dimension = loaded.isCrystal ? loaded.periodicDim : 0
        let reach = (0..<3).map { $0 < dimension ? 2 : 0 }
        var result: [Float] = []
        for i in -reach[0]...reach[0] {
            for j in -reach[1]...reach[1] {
                for k in -reach[2]...reach[2] {
                    let shift: SIMD3<Float> = cell.cartesian(SIMD3(Float(i), Float(j), Float(k)))
                    for other in loaded.atoms {
                        let distance = simd_length(other.coord + shift - atom.coord)
                        if distance > 0.001 { result.append(distance) }
                    }
                }
            }
        }
        return result.sorted()
    }

    private func check(_ loaded: LoadedScene, _ known: Known, _ name: String) throws {
        XCTAssertEqual(formula(loaded), known.formula, name)
        let cell = try XCTUnwrap(loaded.cell, name)
        let lengths = SIMD3(simd_length(cell.a), simd_length(cell.b), simd_length(cell.c))
        for axis in 0..<loaded.periodicDim {
            XCTAssertEqual(lengths[axis], known.lengths[axis], accuracy: 0.01, "\(name): axis \(axis)")
        }
        for (element, expected) in known.neighbours {
            for atom in loaded.atoms where ElementTable.symbol(atom.atomicNumber) == element {
                let near = distances(from: atom, in: loaded)
                guard near.count > expected.count else { XCTFail("\(name): \(element) has no neighbours"); break }
                let mean = near.prefix(expected.count).reduce(0, +) / Float(expected.count)
                XCTAssertEqual(mean, expected.distance, accuracy: 0.02, "\(name): \(element)")
                XCTAssertGreaterThan(near[expected.count], 1.1 * mean, "\(name): \(element) has more neighbours")
            }
        }
    }

    // MARK: WIEN2k

    /// One site per entry: name, atomic number, positions.
    private func wien(_ lattice: String, _ constants: String, _ sites: [(String, Int, [String])]) -> String {
        var text = "test\n\(lattice.padding(toLength: 4, withPad: " ", startingAt: 0))"
            + "LATTICE,NONEQUIV. ATOMS  \(sites.count)\nMODE OF CALC=RELA unit=bohr\n\(constants)\n"
        for (name, number, positions) in sites {
            for (index, position) in positions.enumerated() {
                text += "ATOM= -1: \(position)\n"
                if index == 0 { text += "          MULT= \(positions.count)          ISPLIT= 8\n" }
            }
            text += "\(name)         NPT=  781  R0=.000100000 RMT=2.000000000  Z:\(number).0\n"
            text += String(repeating: "LOCAL ROT.MATRIX:    1.0       0.0000000 0.0000000\n", count: 3)
        }
        return text + "   0      NUMBER OF SYMMETRY OPERATIONS\n"
    }

    /// The lattice letter gives the centring; without it GaAs has 2 atoms instead of 8.
    func testWIEN2kLattices() throws {
        // Corundum without the words of later versions, with fields that touch each other.
        let corundum = """
         Korund R-3c
        R                            2
                     RELA
         8.9894300 8.989430024.543200090.000000090.000000090.0000000
              -1      .3519208     .3519208     .3519208
                        4                  1
              -1      .8519208     .8519208     .8519208
              -1      .1480792     .1480792     .1480792
              -1      .6480792     .6480792     .6480792
        Al               781     .000500000        1.70000       13.00000
                            1.00000000 .00000000 .00000000
                             .000000001.00000000 .00000000
                             .00000000 .000000001.00000000
              -2      .9437520     .5562480     .2500000
                        6                  6
              -2      .5562480     .2500000     .9437520
              -2      .2500000     .9437520     .5562480
              -2      .0562480     .4437520     .7500000
              -2      .4437520     .7500000     .0562480
              -2      .7500000     .0562480     .4437520
        0                781     .000500000        1.70000        8.00000

        """
        // A cell with angle gamma, centred in the plane of a and c.
        let monoclinic = wien("CXZ", "  6.000000  8.000000  7.000000 90.000000 90.000000100.000000",
                              [("Cu", 29, ["X=0.00000000 Y=0.00000000 Z=0.00000000"])])
        let tungsten = wien("B", "  5.981000  5.981000  5.981000 90.000000 90.000000 90.000000",
                            [("W", 74, ["X=0.00000000 Y=0.00000000 Z=0.00000000"])])
        // Three constants only: the angles come from the lattice.
        let tellurium = wien("H", " 9.4100000 9.4100000 11.199000",
                             [("Te", 52, ["X= .7646800  Y= .7646800  Z= 0.0000000",
                                          "X= .2353200  Y= .0000000  Z= 0.3333333",
                                          "X= .0000000  Y= .2353200  Z= 0.6666667"])])
        let files: [(String, LoadedScene, Known)] = [
            ("GaAs", try Parser.load(fixture("gaas.struct")),
             Known(formula: "Ga4As4", lengths: [5.654, 5.654, 5.654], neighbours: ["Ga": (4, 2.448), "As": (4, 2.448)])),
            // Its angles are 0, which means 90 in WIEN2k and XCrySDen.
            ("MoS2", try Parser.load(fixture("mos2.struct")),
             Known(formula: "Mo2S4", lengths: [3.159, 3.159, 12.293], neighbours: ["Mo": (6, 2.42), "S": (3, 2.42)])),
            ("Al2O3", try load(corundum, as: "struct"),
             Known(formula: "Al12O18", lengths: [4.757, 4.757, 12.988], neighbours: ["Al": (6, 1.91), "O": (4, 1.91)])),
            ("Te", try load(tellurium, as: "struct"),
             Known(formula: "Te3", lengths: [4.980, 4.980, 5.926], neighbours: ["Te": (2, 2.83)])),
            ("W", try load(tungsten, as: "struct"),
             Known(formula: "W2", lengths: [3.165, 3.165, 3.165], neighbours: ["W": (8, 2.741)])),
            ("CXZ", try load(monoclinic, as: "struct"),
             Known(formula: "Cu2", lengths: [3.175, 4.233, 3.704], neighbours: ["Cu": (4, 2.439)])),
        ]
        for (name, loaded, known) in files { try check(loaded, known, name) }
        XCTAssertEqual(files[2].1.atoms.last?.label, "O", "the zero in the name of oxygen")

        // What the app writes is a file of the same crystal.
        let mos2 = Scene(loaded: files[1].1)
        let written = try load(StructureWriter.write(mos2, as: .wienStruct), as: "struct")
        try check(written, files[1].2, "MoS2 written and read")
    }

    func testWIEN2kErrorsNameTheLineAndTheProblem() throws {
        let site = [("W", 74, ["X=0.00000000 Y=0.00000000 Z=0.00000000"])]
        let good = "  5.981000  5.981000  5.981000 90.000000 90.000000 90.000000"
        let bad: [(String, Int, String)] = [
            (wien("Q", good, site), 2, "unknown lattice type 'Q'"),
            (wien("P", "  5.981000  5.981000  5.981000 10.000000 20.000000 90.000000", site), 4, "do not make a cell"),
            (wien("P", "  5.981000  5.981000", site), 4, "three lengths"),
            (wien("P", good, [("W", 74, ["X=0.0 Y=no Z=0.0"])]), 5, "three numbers"),
            (wien("P", good, site).replacingOccurrences(of: "ATOMS  1", with: "ATOMS  3")
                .components(separatedBy: "   0   ")[0], 10, "the file ends before the position of an atom"),
        ]
        for (text, line, reason) in bad {
            XCTAssertThrowsError(try load(text, as: "struct")) { error in
                guard case .parse(_, let foundLine, let found)? = error as? ParseError else { return XCTFail("\(error)") }
                XCTAssertEqual(foundLine, line, found)
                XCTAssertTrue(found.contains(reason), "'\(found)' does not say '\(reason)'")
            }
        }
    }
}
