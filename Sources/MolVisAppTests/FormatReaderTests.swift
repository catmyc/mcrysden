import XCTest
import simd
@testable import MolVisApp

/// Quantum ESPRESSO, XYZ, PDB, Gaussian, ORCA and FHI98MD files, with the variants that
/// occur in practice. The expected values are lattice constants, bond lengths and the
/// results of the original XCrySDen.
final class FormatReaderTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("formats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func write(_ text: String, _ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func load(_ text: String, _ name: String) throws -> LoadedScene { try Parser.load(write(text, name)) }

    private func formula(_ loaded: LoadedScene) -> String {
        let kinds = Dictionary(grouping: loaded.atoms) { ElementTable.symbol($0.atomicNumber) }
        return kinds.keys.sorted().map { "\($0)\(kinds[$0]!.count)" }.joined()
    }

    /// The shortest distance between two elements, in a crystal also to the periodic images.
    private func shortest(_ first: String, _ second: String, in loaded: LoadedScene) -> Float {
        let reach = loaded.isCrystal ? 2 : 0
        let cell = loaded.cell ?? Cell(a: .zero, b: .zero, c: .zero)
        func atoms(_ symbol: String) -> [Atom] { loaded.atoms.filter { $0.atomicNumber == ElementTable.atomicNumber(symbol) } }
        var best = Float.infinity
        for i in -reach...reach {
            for j in -reach...reach {
                for k in -reach...reach {
                    let shift: SIMD3<Float> = cell.cartesian(SIMD3(Float(i), Float(j), Float(k)))
                    for a in atoms(first) {
                        for b in atoms(second) {
                            let distance = simd_length(b.coord + shift - a.coord)
                            if distance > 0.001 { best = min(best, distance) }
                        }
                    }
                }
            }
        }
        return best
    }

    private func check(_ loaded: LoadedScene, _ expected: String, _ bonds: [(String, String, Float)], volume: Float? = nil,
                       _ name: String, line: UInt = #line) {
        XCTAssertEqual(formula(loaded), expected, name, line: line)
        for (first, second, length) in bonds {
            XCTAssertEqual(shortest(first, second, in: loaded), length, accuracy: 0.005, "\(name): \(first)-\(second)", line: line)
        }
        if let volume {
            let cell = loaded.cell ?? Cell(a: .zero, b: .zero, c: .zero)
            XCTAssertEqual(abs(simd_dot(cell.a, simd_cross(cell.b, cell.c))), volume, accuracy: 0.001 * volume, name, line: line)
        }
    }

    /// Every text must fail with an error that names the file, the line and the reason.
    private func checkFailures(_ cases: [(text: String, line: Int, reason: String)], _ name: String, line: UInt = #line) throws {
        for (index, bad) in cases.enumerated() {
            let url = try write(bad.text, "\(index)-\(name)")
            XCTAssertThrowsError(try Parser.load(url), "\(name) \(index)", line: line) { error in
                guard case ParseError.parse(let path, let number, let reason) = error else {
                    return XCTFail("\(name) \(index): \(error)", line: line)
                }
                XCTAssertEqual(path, url.path, line: line)
                XCTAssertEqual(number, bad.line, "\(name) \(index): \(reason)", line: line)
                XCTAssertTrue(reason.contains(bad.reason), "\(name) \(index): \(reason)", line: line)
            }
        }
    }

    // MARK: Quantum ESPRESSO input

    private func qeInput(_ system: String, _ cards: String) -> String {
        "&CONTROL\n calculation = 'scf'\n/\n&SYSTEM\n\(system)\n/\n\(cards)\n"
    }

    /// The vectors come from the program latgen of XCrySDen's own sources, for a = 4, b = 5
    /// and c = 6 Å, cosBC = 0.1, cosAC = 0.2 and cosAB = 0.3. Those of -13 are the ones of
    /// Quantum ESPRESSO since version 6.5.
    func testEveryLatticeOfQuantumEspresso() throws {
        let table = """
           1   4.0000   0.0000   0.0000   0.0000   4.0000   0.0000   0.0000   0.0000   4.0000
           2  -2.0000   0.0000   2.0000   0.0000   2.0000   2.0000  -2.0000   2.0000   0.0000
           3   2.0000   2.0000   2.0000  -2.0000   2.0000   2.0000  -2.0000  -2.0000   2.0000
          -3  -2.0000   2.0000   2.0000   2.0000  -2.0000   2.0000   2.0000   2.0000  -2.0000
           4   4.0000   0.0000   0.0000  -2.0000   3.4641   0.0000   0.0000   0.0000   6.0000
           5   2.3664  -1.3663   2.9212   0.0000   2.7325   2.9212  -2.3664  -1.3663   2.9212
          -5  -0.5445   2.8021   2.8021   2.8021  -0.5445   2.8021   2.8021   2.8021  -0.5445
           6   4.0000   0.0000   0.0000   0.0000   4.0000   0.0000   0.0000   0.0000   6.0000
           7   2.0000  -2.0000   3.0000   2.0000   2.0000   3.0000  -2.0000  -2.0000   3.0000
           8   4.0000   0.0000   0.0000   0.0000   5.0000   0.0000   0.0000   0.0000   6.0000
           9   2.0000   2.5000   0.0000  -2.0000   2.5000   0.0000   0.0000   0.0000   6.0000
          -9   2.0000  -2.5000   0.0000   2.0000   2.5000   0.0000   0.0000   0.0000   6.0000
          91   4.0000   0.0000   0.0000   0.0000   2.5000  -3.0000   0.0000   2.5000   3.0000
          10   2.0000   0.0000   3.0000   2.0000   2.5000   0.0000   0.0000   2.5000   3.0000
          11   2.0000   2.5000   3.0000  -2.0000   2.5000   3.0000  -2.0000  -2.5000   3.0000
          12   4.0000   0.0000   0.0000   1.5000   4.7697   0.0000   0.0000   0.0000   6.0000
         -12   4.0000   0.0000   0.0000   0.0000   5.0000   0.0000   1.2000   0.0000   5.8788
          13   2.0000   0.0000  -3.0000   1.5000   4.7697   0.0000   2.0000   0.0000   3.0000
         -13   2.0000   2.5000   0.0000  -2.0000   2.5000   0.0000   1.2000   0.0000   5.8788
          14   4.0000   0.0000   0.0000   1.5000   4.7697   0.0000   1.2000   0.2516   5.8734
        """
        for row in table.split(separator: "\n") {
            let numbers = row.split(separator: " ").map { Float($0)! }
            let ibrav = Int(numbers[0])
            // celldm(4) is the angle between a and b, except for the triclinic lattice.
            let cosines = ibrav == 14 ? "celldm(4) = 0.1, 0.2, 0.3" : "celldm(4) = 0.3, celldm(5) = 0.2"
            for constants in ["A = 4.0, B = 5.0 C = 6.0D0, cosBC = 0.1, cosAC = 0.2, cosAB = 0.3",
                              "celldm(1) = 7.5589045, celldm(2) = 1.25, celldm(3) = 1.5, \(cosines)"] {
                let text = qeInput(" ibrav = \(ibrav), nat = 1, ntyp = 1\n \(constants)", "ATOMIC_POSITIONS crystal\n Cu 1 1 1")
                let loaded = try load(text, "lattice.in")
                let cell = try XCTUnwrap(loaded.cell)
                for (vector, start) in [(cell.a, 1), (cell.b, 4), (cell.c, 7)] {
                    let expected = SIMD3<Float>(numbers[start], numbers[start + 1], numbers[start + 2])
                    XCTAssertLessThan(simd_length(vector - expected), 0.0002, "ibrav = \(ibrav), \(constants)")
                }
                XCTAssertLessThan(simd_length(loaded.atoms[0].coord - (cell.a + cell.b + cell.c)), 0.0001)
            }
        }
    }

    func testStylesOfQuantumEspressoInput() throws {
        let positions = "ATOMIC_POSITIONS crystal\n Cu 0 0 0\n O 1/4 1/4 0.25"
        let face = "0.0 0.5 0.5\n 0.5 0.0 0.5\n 0.5 0.5 0.0"
        // The same crystal in all ways to give a cell: a = 4.2 Å, so 1.8187 Å to a neighbour.
        let zincBlende = [
            "&system ibrav=2 celldm(1)=7.93684 nat=2 ntyp=2 /\n\(positions)",
            "&SYSTEM\n IBRAV = 0, A = 4.2d0, nat = 2 ! comment\n/\nCELL_PARAMETERS cubic\n \(face)\n\(positions)",
            "&system\n ibrav = 0 , nat = 2\n&end\n\(positions)\ncell_parameters {angstrom}\n 0 2.1 2.1\n 2.1 0 2.1\n\n 2.1 2.1 0",
            "&system\n ibrav = 0 nat = 2\n/\nCELL_PARAMETERS (bohr)\n# comment\n 0 3.96842 3.96842\n 3.96842 0 3.96842\n 3.96842 3.96842 0\n\(positions)",
            "&system\n ibrav = 0 nat = 2 celldm (1) = 7.93684\n/\nCELL_PARAMETERS\n \(face)\nAtomic_Positions\n Cu1 0 0 0 0 0 0\n\n o_h 0.5^2 0.125*2 (1-1/2)/2 1 1 1",
            "&system\n ibrav = 2, a = 4.2, nat = 2 /\nATOMIC_POSITIONS (angstrom)\n CU 0 0 0\n O 1.05 0.35*sqrt(9) 1.05D0",
            "&system\n space_group = 216, a = 4.2, nat = 2 /\nATOMIC_POSITIONS crystal_sg\n Cu 0 0 0\n O 0.25 0.25 0.25",
        ]
        for (index, text) in zincBlende.enumerated() {
            check(try load(text, "ZnS\(index).in"), "Cu1O1", [("Cu", "O", 1.8187), ("Cu", "Cu", 2.9698)], volume: 18.522, "style \(index)")
        }
        // PWscf 1.x: ethylene on aluminium, with the atoms after the namelist.
        let ethylene = """
            Eth(GGA:TOP)/Al(001)-2x2
             &input
                ibrav     =  6,
                celldm(1) =  10.84758, celldm(3) =   4.21,
                nat = 6, ntyp = 2,
                tmp_dir = '/scratch/', epsf = 1.0D-3
            /&end
               0.5000000000     0.6158883806     1.3180    1
               0.6616002334     0.7158629261     1.3180    2
               0.3383997666     0.7158629261     1.3180    2

               0.5000000000     0.3841116194     1.3180    1
               0.6616002334     0.2841370739     1.3180    2
               0.3383997666     0.2841370739     1.3180    2
            'C '    1      1    1D0
            'H '    1      2    1D0
            0
            4 4 1
            """
        check(try load(ethylene, "old.inp"), "C2H4", [("C", "C", 1.3305), ("C", "H", 1.0908)], volume: 796.31, "PWscf 1.x")
    }

    /// Only the inequivalent atoms are given; the reader has to find the others.
    func testAtomsFromSpaceGroup() throws {
        func crystal(_ system: String, _ atoms: String) throws -> LoadedScene {
            let count = atoms.split(separator: "\n").count
            return try load(qeInput(" \(system), nat = \(count)", "ATOMIC_POSITIONS (crystal_sg)\n\(atoms)"), "group.in")
        }
        let rutile = try crystal("ibrav = 6, celldm(1) = 8.61889817204, celldm(3) = 0.670915393, space_group = 136",
                                 "Si 0 0 0\nO 0.305707826 0.305707826 0")
        check(rutile, "O4Si2", [("Si", "O", 1.9719), ("Si", "Si", 3.0600)], volume: 63.654, "stishovite")
        // The second origin of diamond lies on a centre of inversion.
        for atom in ["origin_choice = 1|C 0 0 0", "origin_choice = 2|C 1/8 1/8 1/8"] {
            let parts = atom.split(separator: "|").map(String.init)
            let diamond = try crystal("ibrav = 2, A = 3.567, space_group = 227, \(parts[0])", parts[1])
            check(diamond, "C2", [("C", "C", 1.5446)], volume: 11.346, parts[0])
        }
        // Corundum on hexagonal and on rhombohedral axes: always the rhombohedral cell.
        let edges = "A = 5.12700, cosAB = 0.569560, space_group = 167"
        for (axes, atoms) in [("rhombohedral = .false.", "Al 0 0 0.35216\nO 0.30624 0 0.25"),
                              ("ibrav = -5", "Al 0.35216 0.35216 0.35216\nO 0.55624 -0.05624 0.25")] {
            check(try crystal("\(edges), \(axes)", atoms), "Al4O6", [("Al", "O", 1.854), ("Al", "Al", 2.654)], volume: 84.84, axes)
        }
        // Zirconia, with the unique axis b and with c.
        let zirconia = [
            ("A = 5.1505, B = 5.2116, C = 5.3173, cosAC = -0.160396, uniqueb = .true.",
             "Zr 0.2754 0.0395 0.2083\nO 0.0700 0.3317 0.3447\nO 0.4496 0.7569 0.4792"),
            ("A = 5.3173, B = 5.1505, C = 5.2116, cosAB = -0.160396",
             "Zr 0.2083 0.2754 0.0395\nO 0.3447 0.0700 0.3317\nO 0.4792 0.4496 0.7569")
        ]
        for (system, atoms) in zirconia {
            check(try crystal("\(system), space_group = 14", atoms), "O8Zr4", [("Zr", "O", 2.052)], volume: 140.88, system)
        }
    }

    func testProblemsOfQuantumEspressoInput() throws {
        let atoms = "ATOMIC_POSITIONS crystal\nCu 0 0 0"
        try checkFailures([
            ("&system ibrav=2 A=4 nat=1\n\(atoms)\n", 1, "&system has no end"),
            (qeInput("ibrav = 15, A = 4, nat = 1", atoms), 0, "ibrav = 15 is no lattice"),
            (qeInput("ibrav = two, A = 4, nat = 1", atoms), 5, "ibrav is no whole number: two"),
            (qeInput("ibrav = 4, A = 4, nat = 1", atoms), 0, "ibrav = 4 needs a positive celldm(3) or C"),
            (qeInput("ibrav = 12, A = 4, B = 4, C = 4, cosAB = 120, nat = 1", atoms), 0, "needs the cosine"),
            (qeInput("ibrav = 1, A = 4, celldm(1) = 8, nat = 1", atoms), 0, "both celldm(1) and A"),
            (qeInput("ibrav = 0, nat = 1", atoms), 0, "ibrav = 0 needs CELL_PARAMETERS"),
            (qeInput("ibrav = 0, nat = 1", "CELL_PARAMETERS bohr\n1 0 0\n0 1 0\n1 1 0\n\(atoms)"), 7, "lie in one plane"),
            (qeInput("ibrav = 0, nat = 1", "CELL_PARAMETERS bohr\n1 0 0\n0 1 0\n\(atoms)"), 7, "needs three vectors"),
            (qeInput("ibrav = 1, A = 4, nat = 2", atoms), 7, "lists 1 atoms, but nat is 2"),
            (qeInput("ibrav = 1, A = 4, nat = 1", "ATOMIC_POSITIONS crystal\nCu 0 0 nan"), 8, "no number: nan"),
            (qeInput("ibrav = 1, A = 4, nat = 1", "ATOMIC_POSITIONS crystal\nCu 0 0"), 8, "three numbers"),
            (qeInput("ibrav = 1, A = 4, nat = 1", "ATOMIC_POSITIONS crystal\nCu 0 0 \(String(repeating: "(", count: 9999))"), 8, "no number"),
            (qeInput("ibrav = 1, A = 4, nat = 1", "ATOMIC_POSITIONS inches\nCu 0 0 0"), 7, "unknown unit"),
            (qeInput("ibrav = 1, A = 4, nat = 1", "K_POINTS gamma"), 0, "no ATOMIC_POSITIONS"),
            (qeInput("ibrav = 1, A = 4, nat = 1, space_group = 227", "ATOMIC_POSITIONS crystal_sg\nC 0 0 0"), 0, "does not have space group 227"),
            (qeInput("ibrav = 2, A = 4, nat = 1, space_group = 227", "ATOMIC_POSITIONS crystal_sg\nC 8a"), 8, "Wyckoff"),
            ("&input\n ibrav = 1, celldm(1) = 8, nat = 2, ntyp = 1\n&end\n0 0 0 1\n'Cu' 1 1 1.0\n", 0, "1 atoms follow the namelist"),
        ], "bad.in")
    }

    // MARK: Quantum ESPRESSO output

    /// The top of an output for a box of 4 Å with a molecule of water.
    private func qeOutput(unit: String = "alat", atoms: [String]? = nil) -> String {
        let water = ["O   tau(   1) = (   0.5000000   0.5000000   0.5000000  )",
                     "H1  tau(   2) = (   0.6892500   0.5000000   0.6465000  )",
                     "H2  tau(   3) = (   0.3107500   0.5000000   0.6465000  )"]
        let rows = (atoms ?? water).enumerated().map { "         \($0.offset + 1)           \($0.element)" }
        return """
             bravais-lattice index     =            1
             lattice parameter (\(unit))  =       7.5589  a.u.
             number of atoms/cell      =            3

             celldm(1)=   7.558905  celldm(2)=   0.000000  celldm(3)=   0.000000

             crystal axes: (cart. coord. in units of \(unit))
                       a(1) = (   1.000000   0.000000   0.000000 )
                       a(2) = (   0.000000   1.000000   0.000000 )
                       a(3) = (   0.000000   0.000000   1.000000 )

             site n.     atom                  positions (\(unit) units)
        \(rows.joined(separator: "\n"))

           Crystallographic axes

             site n.     atom                  positions (cryst. coord.)
                 1           O   tau(   1) = (  0.1000000  0.1000000  0.1000000  )

        """
    }

    private let qeForces = """
             Forces acting on atoms (cartesian axes, Ry/au):

             atom    1 type  1   force =     0.00000000    0.00000000    0.01000000
             atom    2 type  2   force =     0.00000000    0.00000000   -0.00500000
             atom    3 type  2   force =     0.00000000    0.00000000   -0.00500000

        """

    /// The starting structure stands at the top. The steps follow in three different forms.
    func testStructuresOfQuantumEspressoOutput() throws {
        let water: [(String, String, Float)] = [("O", "H", 0.957), ("H", "H", 1.514)]
        let single = try load(qeOutput() + qeForces, "scf.out")
        check(single, "H2O1", water, volume: 64, "single calculation")
        XCTAssertEqual(single.atoms.map(\.label), ["O", "H1", "H2"])
        XCTAssertEqual(single.atoms[0].force?.z ?? 0, 0.01 * ForceParser.ryPerAu_to_eVPerAng, accuracy: 1e-4)

        // Every step has the hydrogen atoms 0.01 alat further out than the one before.
        func step(_ n: Int, _ row: (String, String, String) -> String) -> String {
            let x = String(format: "%.9f", 0.18925 + 0.01 * Double(n))
            return [row("O", "0", "0"), row("H1", x, "0.1465"), row("H2", "-" + x, "0.1465")].joined(separator: "\n") + "\n"
        }
        let named = { (name: String, x: String, z: String) in "\(name)  \(x)  0.0  \(z)" }
        let numbered = { (name: String, x: String, z: String) in "  \(x)  0.0  \(z)  \(name == "O" ? 1 : 2)" }
        let search = "\n     Search of equilibrium positions: iteration #    1, scf threshold 2.01E-07\n\n"
        let final = "\n     Final estimate of positions\n"
        let outputs = [
            "PWscf 1.2": qeOutput(unit: "a_0") + qeForces + search + step(1, named) + qeForces + final + step(2, named),
            "PWscf 0.0": qeOutput(unit: "a_0") + qeForces + search + step(1, numbered) + qeForces + final + step(2, numbered),
            "cards": qeOutput() + qeForces + "ATOMIC_POSITIONS (alat)\n" + step(1, named) + qeForces
                + "     Final estimate of positions\n\nATOMIC_POSITIONS (alat)\n" + step(2, named)
                // The last calculation of a variable-cell relaxation prints the top again.
                + qeOutput() + qeForces
        ]
        for (name, text) in outputs {
            let url = try write(text, "\(name).out")
            XCTAssertEqual(Parser.frameCount(url), 3, name)
            for frame in 0..<3 {
                let loaded = try Parser.load(url, frameIndex: frame)
                let half = 4 * (0.18925 + 0.01 * Float(frame))
                check(loaded, "H2O1", [("H", "H", 2 * half), ("O", "H", (half * half + 0.586 * 0.586).squareRoot())],
                      volume: 64, "\(name), frame \(frame)")
                XCTAssertEqual(loaded.atoms.map(\.label), ["O", "H1", "H2"], name)
                XCTAssertEqual(loaded.forceSet != nil, frame < 2 || name == "cards", "\(name), frame \(frame)")
            }
        }
        // The energies of a k-point mesh do not take the place of the atoms.
        var scene = Scene(loaded: single)
        scene.bandStructure = BandStructure(kPoints: [], fermiEnergy: nil, nSpin: 1, kPointsPerSpin: 0, isMesh: true)
        XCTAssertNil(scene.plottedBands)
        scene.bandStructure?.isMesh = false
        XCTAssertNotNil(scene.plottedBands)

        try checkFailures([
            (qeOutput(atoms: ["O   tau(   1) = (   0.5   0.5   0.5  )"]), 0, "no complete list of atoms"),
            ("Program PWSCF v.6.5 starts\n", 0, "no complete list of atoms")
        ], "cut.out")
    }

    // MARK: XYZ and PDB

    private func symbols(_ loaded: LoadedScene) -> [String] { loaded.atoms.map { ElementTable.symbol($0.atomicNumber) } }

    func testLabelsAndFramesOfXYZ() throws {
        let names = ["C01", "cl", "FE2+", "Ow", "8", "H1'", "Ca", "D", "Xe"]
        let rows = names.enumerated().map { "\($0.element) \(2 * $0.offset) 0 0.5  0.1 -0.2 0.3" }
        let labelled = try load("\n 9 atoms\nany text\n\(rows.joined(separator: "\n\n"))\n", "labels.xyz")
        XCTAssertEqual(symbols(labelled), ["C", "Cl", "Fe", "O", "O", "H", "Ca", "H", "Xe"])
        XCTAssertEqual(labelled.atoms.map(\.coord.x), (0..<9).map { Float(2 * $0) })
        XCTAssertEqual(labelled.title, "any text")
        XCTAssertFalse(labelled.isCrystal)

        // Frames may differ in their atoms, and blank lines or Windows line ends may separate them.
        let frames = "2\r\nfirst\r\nO 0 0 0\r\nH 0 0 0.96\r\n\r\n1\r\n\r\nO 0 0 0\r\n2\r\nlast\r\nO 0 0 0\r\nH 0 0 1.1\r\n"
        for (name, text, notice) in [("whole.xyz", frames, nil),
                                     ("cut.xyz", frames + "2\nmore\nO 0 0 0\n", "Only the first 3 frames can be read")] {
            let url = try write(text, name)
            let reader = try XCTUnwrap(TrajectoryReader(url: url, format: nil), name)
            XCTAssertEqual(reader.frameCount, 3, name)
            XCTAssertEqual(try (0..<3).map { try reader.frame(at: $0).atoms.count }, [2, 1, 2], name)
            let last = try Parser.load(url, frameIndex: 2)
            check(last, "H1O1", [("H", "O", 1.1)], name)
            XCTAssertEqual(last.notices.first?.hasPrefix(notice ?? "-"), notice == nil ? nil : true, name)
        }
        try checkFailures([
            ("", 0, "empty"), ("H 0 0 0\n", 1, "no atom count"), ("0\n\n", 1, "no atom count"),
            ("2\nwater\nO 0 0 0\n", 3, "ends before the last atom"), ("3\n", 1, "ends after the number"),
            ("2\nwater\nO 0 0 0\nH 0 0\n", 4, "three coordinates"), ("1\n\nO 0 0 nan\n", 3, "not a finite number")
        ], "bad.xyz")
    }

    func testCellAndColumnsOfExtendedXYZ() throws {
        func text(_ pbc: String, length: Int = 4) -> String {
            """
            2
            Lattice="\(length) 0 0 0 5 0 0 0 6" energy=-1.5 Properties=id:I:1:pos:R:3:species:S:1:forces:R:3\(pbc)
            1 0 0 0 Si 0 0 0
            2 1 2.5 4.5 O 0 0 1

            """
        }
        for (pbc, dimensions) in [("", 3), (" pbc=\"T T T\"", 3), (" pbc=\"T T F\"", 2), (" pbc=\"T F F\"", 1),
                                  (" pbc=\"F F F\"", 0)] {
            let loaded = try load(text(pbc), "extended.xyz")
            XCTAssertEqual(symbols(loaded), ["Si", "O"], pbc)
            XCTAssertEqual(loaded.atoms[1].coord, SIMD3(1, 2.5, 4.5), pbc)
            XCTAssertEqual(loaded.isCrystal, dimensions > 0, pbc)
            XCTAssertEqual(loaded.periodicDim, dimensions, pbc)
            XCTAssertEqual(loaded.title, "extended.xyz", pbc)
        }
        // The cell may change from frame to frame.
        let run = try write(text("") + text("", length: 8), "run.xyz")
        XCTAssertEqual(try (0..<2).map { try Parser.load(run, frameIndex: $0).cell?.a.x }, [4, 8])
        try checkFailures([
            ("1\nProperties=species:S:1\nO 0 0 0\n", 2, "species and pos"),
            ("1\nLattice=\"4 0 0\"\nO 0 0 0\n", 2, "nine numbers"), ("1\nLattice=\"4 0 0 4 0 0 0 0 6\"\nO 0 0 0\n", 2, "no volume"),
            ("1\nProperties=pos:R:3:species:S:1\n0 0 0\n", 3, "a name and three")
        ], "bad.xyz")
    }

    /// The same crystal in the forms that VASP and other programs write.
    func testStylesOfPOSCAR() throws {
        let cell = "4 0 0\n0 5 0\n0 0 6\n", atoms = "1 1\nDirect\n0 0 0\n0.25 0.5 0.75\n"
        let styles = [
            "plain": "t\n1\n\(cell)Si O\n\(atoms)",
            "names of potentials": "t\n1\n\(cell)Si_pv O_s\n\(atoms)",
            "hashes of VASP 6": "t\n1\n\(cell)Si_pv/1a2b3c O/4d5e6f\n\(atoms)",
            "elements in the title": "Si O\n1\n\(cell)\(atoms)",
            "one factor": "t\n2\n2 0 0\n0 2.5 0\n0 0 3\nSi O\n1 1\nCartesian\n0 0 0\n0.5 1.25 2.25\n",
            "volume": "t\n-120\n2 0 0\n0 2.5 0\n0 0 3\nSi O\n1 1\nCartesian\n0 0 0\n0.5 1.25 2.25\n",
            "a factor for each axis": "t\n2 1 3\n2 0 0\n0 5 0\n0 0 2\nSi O\n1 1\nCartesian\n0 0 0\n0.5 2.5 1.5\n"
        ]
        for (name, text) in styles {
            let loaded = try load(text, "style.vasp")
            XCTAssertEqual(symbols(loaded), ["Si", "O"], name)
            XCTAssertEqual(loaded.atoms.map(\.label), ["Si", "O"], name)
            let axes = try XCTUnwrap(loaded.cell, name)
            XCTAssertLessThan(simd_distance(SIMD3(axes.a.x, axes.b.y, axes.c.z), SIMD3(4, 5, 6)), 1e-4, name)
            XCTAssertLessThan(simd_distance(loaded.atoms[1].coord, SIMD3(1, 2.5, 4.5)), 1e-4, name)
            XCTAssertEqual(loaded.notices, [], name)
        }
        let nameless = try load("my crystal\n1\n\(cell)\(atoms)", "nameless.vasp")
        XCTAssertEqual(nameless.atoms.count, 2)
        XCTAssertEqual(nameless.notices.first?.contains("does not name its elements"), true)
    }

    /// A record of a PDB file; `name` fills the columns 13 to 16.
    private func pdbAtom(_ name: String, _ residue: String, _ x: Double, element: String = "", hetero: Bool = false) -> String {
        "\(hetero ? "HETATM" : "ATOM  ")    1 \(name) \(residue) A   1    "
            + String(format: "%8.3f%8.3f%8.3f  1.00  0.00          %@", x, 0.0, 0.0, element) + "\n"
    }

    func testElementsCellAndModelsOfPDB() throws {
        let atoms = [(" CA ", "ALA", "", "C"), ("CA  ", "ALA", "", "C"), ("HG11", "VAL", "", "H"), ("1HB ", "ALA", "", "H"),
                     (" OXT", "GLY", "", "O"), ("ZN  ", " ZN", "", "Zn"), ("CA  ", " CA", "", "Ca"), ("FE  ", "HEM", "", "Fe"),
                     (" CL1", "LIG", "CL", "Cl"), ("Pt  ", "UNK", "", "Pt"), (" D  ", "DOD", " D", "H"), (" NA ", "HEM", " N", "N")]
        let records = atoms.enumerated().map { pdbAtom($0.element.0, $0.element.1, 3 * Double($0.offset), element: $0.element.2) }
        XCTAssertEqual(symbols(try load(records.joined(), "elements.pdb")), atoms.map(\.3))

        func model(_ number: Int, _ length: Double) -> String {
            "MODEL        \(number)\n" + pdbAtom(" O  ", "HOH", 0) + pdbAtom(" H1 ", "HOH", length, hetero: true) + "ENDMDL\n"
        }
        let cell = "CRYST1   10.000   10.000   20.000  90.00  90.00 120.00 "
        let text = "TITLE     TWO MODELS\n\(cell)P 1           1\n\(model(1, 0.96))\(model(2, 1.2))END\n"
        let url = try write(text, "models.pdb")
        XCTAssertEqual(Parser.frameCount(url), 2)
        let second = try Parser.load(url, frameIndex: 1)
        check(second, "H1O1", [("H", "O", 1.2)], volume: 1732.05, "second model")
        XCTAssertEqual(second.title, "TWO MODELS")
        // With another group the file holds only a part of the cell, so it is shown as a molecule.
        XCTAssertFalse(try load(text.replacingOccurrences(of: "P 1   ", with: "P 21  "), "group.pdb").isCrystal)

        try checkFailures([
            ("HEADER    NOTHING\nEND\n", 0, "no ATOM or HETATM"),
            ("HEADER    CUT\n" + pdbAtom(" O  ", "HOH", 0) + "ATOM      2  H   HOH A   1       0.9", 3, "columns 31 to 54")
        ], "bad.pdb")
    }

    // MARK: Compressed files

    /// Runs gzip on a file and returns the compressed one, which has another folder.
    private func compress(_ url: URL, as name: String? = nil) throws -> URL {
        let packed = folder.appendingPathComponent((name ?? url.lastPathComponent) + ".gz")
        XCTAssertTrue(FileManager.default.createFile(atPath: packed.path, contents: nil))
        let gzip = Process()
        gzip.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        gzip.arguments = ["-c", url.path]
        gzip.standardOutput = try FileHandle(forWritingTo: packed)
        try gzip.run()
        gzip.waitUntilExit()
        return packed
    }

    func testCompressedFilesOfEveryFormat() throws {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let names = ["h2o.xyz", "ala.pdb", "nacl.cif", "gaas.struct", "crystal_mgo.r1", "si.pwi", "si.anim_3to1.axsf",
                     "si.grid.xsf", "N2O.cube", "orca.orca", "si_relax.out", "fhi_gaas_surface.fhi", "MgB2.bxsf"]
        for name in names {
            let plain = fixtures.appendingPathComponent(name)
            let packed = try compress(plain)
            let expected = try Parser.load(plain), found = try Parser.load(packed)
            XCTAssertEqual(found.atoms.map(\.coord), expected.atoms.map(\.coord), name)
            XCTAssertEqual(found.scalarField?.values, expected.scalarField?.values, name)
            XCTAssertEqual(found.fermiSurface == nil, expected.fermiSurface == nil, name)
            let count = Parser.frameCount(plain)
            XCTAssertEqual(Parser.frameCount(packed), count, name)
            let player = TrajectoryReader(url: packed, format: nil)
            XCTAssertEqual(player?.frameCount ?? 0, count > 1 ? count : 0, name)
            if let player {
                XCTAssertEqual(try player.frame(at: count - 1).atoms.map(\.coord),
                               try Parser.load(plain, frameIndex: count - 1).atoms.map(\.coord), name)
            }
        }
        // The content decides about ".out" also in a compressed file.
        let orca = try compress(fixtures.appendingPathComponent("orca.orca"), as: "orca.out")
        XCTAssertEqual(try Parser.load(orca).atoms.count, try Parser.load(fixtures.appendingPathComponent("orca.orca")).atoms.count)
    }

    func testProblemsOfCompressedFiles() throws {
        let packed = try compress(write("2\nwater\nO 0 0 0\nH 0 0\n", "bad.xyz"))
        let whole = try Data(contentsOf: compress(write(String(repeating: "H 0 0 0\n", count: 9999), "long.xyz")))
        let cut = folder.appendingPathComponent("cut.xyz.gz")
        try whole.prefix(whole.count / 2).write(to: cut)
        let zeros = folder.appendingPathComponent("zeros.xyz")
        XCTAssertTrue(FileManager.default.createFile(atPath: zeros.path, contents: nil))
        let file = try FileHandle(forWritingTo: zeros)
        try file.truncate(atOffset: UInt64(SourceFile.sizeLimit) + 1)
        for (url, reason) in [(packed, ".gz:4: an atom needs"), (cut, "damaged"), (try write("1\n\nH 0 0 0\n", "plain.xyz.gz"), "damaged"),
                              (try compress(zeros), "more than 200 MB")] {
            XCTAssertThrowsError(try Parser.load(url)) { error in
                XCTAssertTrue("\(error)".hasPrefix(url.path) && "\(error)".contains(reason), "\(error)")
            }
        }
        // A copy exists as long as somebody reads it.
        let first = try compress(write("1\n\nH 0 0 0\n", "first.xyz"))
        var source: SourceFile? = try SourceFile.open(first)
        let copy = try XCTUnwrap(source?.readable)
        XCTAssertEqual(try SourceFile.open(first).readable, copy)
        _ = try Parser.load(compress(write("1\n\nH 0 0 0\n", "second.xyz")))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        source = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.deletingLastPathComponent().path))
    }
}
