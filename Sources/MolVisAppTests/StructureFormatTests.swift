import XCTest
import simd
@testable import MolVisApp

/// A file must give the structure that it stands for: composition, cell and the
/// distances to the nearest neighbours, as known from the chemistry.
///
/// The three readers here make the atoms of the cell from those of the asymmetric unit.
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

    // MARK: CRYSTAL

    /// The flags and the group decide on the cell, keywords after the atoms cut or repeat it.
    func testCRYSTALInput() throws {
        let known: [(String, Known)] = [
            ("mgo", Known(formula: "Mg4O4", lengths: [4.21, 4.21, 4.21], neighbours: ["Mg": (6, 2.105), "O": (6, 2.105)])),
            ("ZnS", Known(formula: "S4Zn4", lengths: [5.42, 5.42, 5.42], neighbours: ["Zn": (4, 2.347), "S": (4, 2.347)])),
            ("rutile", Known(formula: "O4Ti2", lengths: [4.59, 4.59, 2.96], neighbours: ["Ti": (6, 1.955), "O": (3, 1.955)])),
            ("corundum", Known(formula: "Al12O18", lengths: [4.76, 4.76, 12.993], neighbours: ["Al": (6, 1.914)])),
            // A rhombohedral cell of 6.36 Å and 46.833 degrees, read as a hexagonal one before.
            ("calcite", Known(formula: "C6Ca6O18", lengths: [5.055, 5.055, 16.952],
                              neighbours: ["C": (3, 1.23), "Ca": (6, 2.41)])),
            ("chabazite", Known(formula: "O72Si36", lengths: [13.831, 13.831, 14.990], neighbours: ["Si": (4, 1.65)])),
            // A group named by a symbol with other axes than the standard ones.
            ("argonite", Known(formula: "C4Ca4O12", lengths: [4.962, 7.971, 5.739], neighbours: ["C": (3, 1.28)])),
            ("urea", Known(formula: "C2H8N4O2", lengths: [5.565, 5.565, 4.684], neighbours: ["H": (1, 1.01)])),
            // Ten layers with one atom each in the smallest cell of the stepped surface.
            ("Pt322", Known(formula: "Pt10", lengths: [2.772, 11.429, 0], neighbours: [:])),
            // Three periods. Positions are fractions along the chain and Å across it.
            ("polymer", Known(formula: "C12H6", lengths: [7.321, 0, 0], neighbours: ["H": (1, 1.10)])),
        ]
        for (name, expected) in known {
            let loaded = try Parser.load(fixture("crystal_\(name).r1"))
            try check(loaded, expected, name)
            XCTAssertEqual(loaded.symmetryInputCompleteness, .complete, name)
            XCTAssertEqual(loaded.notices, [], name)
        }
        let cluster = try Parser.load(fixture("crystal_cluster.r1"))
        XCTAssertEqual(formula(cluster), "O8Zr1")
        XCTAssertFalse(cluster.isCrystal)

        // The second origin is the default, as in CRYSTAL; 1 asks for the first one.
        for (origin, position) in [(0, "0.125 0.125 0.125"), (1, "0. 0. 0.")] {
            let diamond = try load("diamond\nCRYSTAL\n0 0 \(origin)\n227\n3.567\n1\n6 \(position)\nSUPERCEL\n-1 1 1\n1 -1 1\n1 1 -1\nEND\n",
                                   as: "r1")
            try check(diamond, Known(formula: "C8", lengths: [3.567, 3.567, 3.567], neighbours: ["C": (4, 1.545)]), "origin \(origin)")
        }
        // A layer group, with positions across the layer in Å.
        let graphene = try load("graphene\nSLAB\n80\n2.46\n1\n6 0.33333 0.66667 0.\nATOMDISP\n1\n1 0. 0. 0.1\nEND\n", as: "r1")
        try check(graphene, Known(formula: "C2", lengths: [2.46, 2.46, 0], neighbours: ["C": (3, 1.42)]), "graphene")
        XCTAssertEqual(graphene.notices, ["The file also asks for ATOMDISP, which is not supported and not applied."])
    }

    // MARK: CIF

    private func cif(_ cell: String, _ symmetry: String, _ atoms: [String]) -> String {
        let names = ["length_a", "length_b", "length_c", "angle_alpha", "angle_beta", "angle_gamma"]
        let lines = zip(names, cell.split(separator: " ")).map { "_cell_\($0) \($1)\n" }.joined()
        return "data_test\n\(lines)\(symmetry)\nloop_\n_atom_site_label\n_atom_site_fract_x\n_atom_site_fract_y\n_atom_site_fract_z\n"
            + atoms.joined(separator: "\n") + "\n"
    }

    /// Without a list of operations the name of the space group must do, if it leaves no choice.
    func testCIFSymmetry() throws {
        let hexagonal = "4.988 4.988 17.061 90 90 120", rhombohedral = "6.36 6.36 6.36 46.833 46.833 46.833"
        let cubic = "3.567 3.567 3.567 90 90 90", carbon = ["C1 0.125 0.125 0.125"]
        let diamond = Known(formula: "C8", lengths: [3.567, 3.567, 3.567], neighbours: ["C": (4, 1.545)])
        let complete: [(String, String, Known)] = [
            ("rock salt", cif("5.64 5.64 5.64 90 90 90", "_symmetry_space_group_name_H-M 'F m -3 m'", ["Na 0 0 0", "Cl 0.5 0.5 0.5"]),
             Known(formula: "Cl4Na4", lengths: [5.64, 5.64, 5.64], neighbours: ["Na": (6, 2.82), "Cl": (6, 2.82)])),
            // The threefold axes are at 1/3 and 2/3, whatever the number of decimals.
            ("MgB2", cif("3.086 3.086 3.524 90 90 120", "_space_group_name_H-M_alt 'P 6/m m m'", ["Mg 0 0 0", "B 0.333 0.667 0.5"]),
             Known(formula: "B2Mg1", lengths: [3.086, 3.086, 3.524], neighbours: ["B": (3, 1.782), "Mg": (12, 2.506)])),
            ("MgB2 operations", cif("3.086 3.086 3.524 90 90 120", "loop_\n_symmetry_equiv_pos_as_xyz\n'x,y,z'\n'-y,x-y,z'\n'-x+y,-x,z'\n'-x,-y,-z'\n'y,-x+y,-z'\n'x-y,x,-z'",
                                    ["Mg 0 0 0", "B 0.3333 0.6667 0.5"]),
             Known(formula: "B2Mg1", lengths: [3.086, 3.086, 3.524], neighbours: ["B": (3, 1.782)])),
            // The cell tells hexagonal axes from rhombohedral ones.
            ("calcite, hexagonal", cif(hexagonal, "_symmetry_Int_Tables_number 167", ["Ca 0 0 0", "C 0 0 0.25", "O 0.2578 0 0.25"]),
             Known(formula: "C6Ca6O18", lengths: [4.988, 4.988, 17.061], neighbours: ["C": (3, 1.286), "Ca": (6, 2.357)])),
            ("calcite, rhombohedral", cif(rhombohedral, "_symmetry_Int_Tables_number 167", ["Ca 0 0 0", "C .25 .25 .25", "O .007 .493 .25"]),
             Known(formula: "C2Ca2O6", lengths: [6.36, 6.36, 6.36], neighbours: ["C": (3, 1.23), "Ca": (6, 2.41)])),
            ("diamond, Hall symbol", cif(cubic, "_symmetry_space_group_name_Hall '-F 4vw 2vw 3'", carbon), diamond),
            ("diamond, origin 2", cif(cubic, "_symmetry_space_group_name_H-M 'F d -3 m :2'", carbon), diamond),
            ("diamond, origin 1", cif(cubic, "_symmetry_space_group_name_H-M 'F d -3 m S'", ["C 0 0 0"]), diamond),
            ("olivine", cif("4.756 10.207 5.980 90 90 90", "_symmetry_space_group_name_H-M 'P b n m'", ["Si 0.4262 0.0940 0.25"]),
             Known(formula: "Si4", lengths: [4.756, 10.207, 5.980], neighbours: [:])),
            ("P 21/n", cif("7 8 9 90 90 90", "_symmetry_space_group_name_H-M 'P 21/n'", ["Cu 0 0 0", "O 0.1 0.2 0.3"]),
             Known(formula: "Cu2O4", lengths: [7, 8, 9], neighbours: [:])),
        ]
        for (name, text, expected) in complete {
            let loaded = try load(text, as: "cif")
            try check(loaded, expected, name)
            XCTAssertEqual(loaded.symmetryInputCompleteness, .complete, name)
            XCTAssertEqual(loaded.notices, [], name)
        }
        // The glide plane n of the monoclinic group is across b, not across a or c.
        let copper = try load(complete[9].1, as: "cif").atoms.filter { $0.atomicNumber == 29 }
        XCTAssertEqual(simd_distance(copper[0].coord, copper[1].coord), simd_length(SIMD3<Float>(3.5, 4, 4.5)), accuracy: 0.001)

        let incomplete: [(String, String)] = [
            (cif(cubic, "_symmetry_space_group_name_H-M 'F d -3 m'", carbon), "has several origins"),
            (cif("4 5 6 90 90 90", "_symmetry_Int_Tables_number 62", carbon), "has several settings"),
            (cif("5 5 6 90 90 90", "_symmetry_space_group_name_H-M 'P m -3 m'", carbon), "the cell does not have the symmetry"),
            (cif(cubic, "_symmetry_space_group_name_H-M 'P m -3 m'\n_symmetry_Int_Tables_number 225", carbon), "whose number is not 225"),
            (cif(cubic, "_symmetry_space_group_name_H-M 'Q 7'", carbon), "is unknown"),
            (cif(cubic, "_symmetry_equiv_pos_as_xyz x,y,foo", carbon), "'x,y,foo' is not a symmetry operation"),
        ]
        for (text, reason) in incomplete {
            let scene = Scene(loaded: try load(text, as: "cif"))
            XCTAssertEqual(scene.atoms.count, 1, reason)
            XCTAssertEqual(scene.crystalSymmetry?.unavailableReason, .incompleteInput(.asymmetricUnit), reason)
            XCTAssertTrue(scene.messages.first?.contains(reason) == true, "\(scene.messages) does not say '\(reason)'")
        }
    }

    func testCIFSyntax() throws {
        let text = """
        \u{FEFF}# comment
        data_global
        _publ_section_title
        ;
         text over some lines, with loop_ and _cell_length_a 3
        ;
        data_second
        _CELL_length_a 10.0(2)
        _cell_length_b 11.0 # comment
        _cell_length_c 12.0
        loop_
        _space_group_symop.id
        _space_group_symop.operation_xyz
        1 'x, y, z' 2 "1/2 - X, -y, +z"
        loop_
        _atom_site_aniso_label
        _atom_site_aniso_U_11
        C1 0.1
        loop_
        _atom_site_label
        _atom_site_type_symbol
        _atom_site_fract_x
        _atom_site_fract_y
        _atom_site_fract_z
        _atom_site_calc_flag
        'the atom's name' Fe3+ 0.1(1) .2 -3.0E-1 d
        D1 D 0.15 0.2 0.3 d
        Cg1 C 0.5 0.5 0.5 dum
        H1 H ? ? . calc

        """
        for ending in ["\n", "\r\n"] {
            let loaded = try load(text.replacingOccurrences(of: "\n", with: ending), as: "cif")
            XCTAssertEqual(formula(loaded), "Fe2H2")
            XCTAssertEqual(loaded.title, "second")
            let iron = loaded.atoms.filter { $0.atomicNumber == 26 }.map(\.coord)
            XCTAssertEqual(simd_distance(iron[0], SIMD3(1, 2.2, 8.4)), 0, accuracy: 1e-4)
            XCTAssertEqual(simd_distance(iron[1], SIMD3(4, 8.8, 8.4)), 0, accuracy: 1e-4)
        }
        let bad: [(String, Int, String)] = [
            (text.replacingOccurrences(of: ".2 -3.0E-1", with: ".2 low"), 26, "a coordinate that is no number"),
            (text.replacingOccurrences(of: "11.0", with: "?"), 0, "does not give its lengths"),
            ("data_empty\n_cell_length_a 3\n", 0, "no positions of atoms"),
        ]
        for (contents, line, reason) in bad {
            XCTAssertThrowsError(try load(contents, as: "cif")) { error in
                let found = (error as? ParseError)?.reason ?? "\(error)"
                XCTAssertTrue(found.contains(reason), found)
                if line > 0 { XCTAssertTrue(found.hasPrefix("line \(line):"), found) }
            }
        }
    }
}
