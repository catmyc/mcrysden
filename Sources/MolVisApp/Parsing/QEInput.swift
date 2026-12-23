import Foundation
import MolEnvParse
import simd

/// Reads the structure from an input file of Quantum ESPRESSO's pw.x: the namelist
/// &system with the cards CELL_PARAMETERS and ATOMIC_POSITIONS. PWscf 1.x had no cards;
/// there the atoms follow the namelist &input as lines of "x y z type".
struct QEInput {
    private let input: FortranNamelists
    private let group: String
    /// 0 when the file does not say how many atoms there are.
    private let atomCount: Int
    private var ibrav: Int?
    private var spaceGroup: SpaceGroup?
    private let isUniqueB, usesHexagonalAxes: Bool
    private var lattice = QELattice()
    private var hasEdges = false
    /// The unit "alat" in Å; 0 while it is not known.
    private var alat = 0.0
    private let cards: Cards

    private static let atomLimit = 500_000

    static func parse(_ text: String) throws -> LoadedScene {
        var reader = try QEInput(FortranNamelists(text))
        return try reader.structure()
    }

    private init(_ input: FortranNamelists) throws {
        self.input = input
        group = input.firstLine["system"] != nil ? "system" : "input"
        cards = Cards(input.otherLines)
        atomCount = try input.integer("nat", of: group) ?? 0
        guard (0...Self.atomLimit).contains(atomCount) else {
            throw TextProblem(reason: "nat = \(atomCount) is not between 1 and \(Self.atomLimit)")
        }
        ibrav = try input.integer("ibrav", of: group)
        isUniqueB = try input.flag("uniqueb", of: group) ?? false
        usesHexagonalAxes = try input.flag("rhombohedral", of: group) == false
        if cards.positions?.names("CRYSTAL_SG") == true {
            let spaceGroup = try readSpaceGroup()
            ibrav = ibrav ?? spaceGroup.ibrav(uniqueB: isUniqueB)
            self.spaceGroup = spaceGroup
        }
        try readLattice()
    }

    /// Either A, B, C in Å with the cosines, or celldm(1...6), in bohr and as ratios.
    private mutating func readLattice() throws {
        func number(_ name: String) throws -> Double { try input.number(name, of: group) ?? 0 }
        lattice.a = try number("a")
        hasEdges = lattice.a != 0
        let celldm = try (1...6).map { try number("celldm(\($0))") }
        if hasEdges {
            guard celldm[0] == 0 else {
                throw TextProblem(reason: "both celldm(1) and A are set; Quantum ESPRESSO allows only one of them")
            }
            lattice.b = try number("b")
            lattice.c = try number("c")
            lattice.cosBC = try number("cosbc")
            lattice.cosAC = try number("cosac")
            lattice.cosAB = try number("cosab")
        } else {
            lattice.a = celldm[0] * QELattice.bohr
            lattice.b = celldm[1] * lattice.a
            lattice.c = celldm[2] * lattice.a
            lattice.cosBC = celldm[3]
            lattice.cosAC = celldm[4]
            // Only the triclinic lattice has three angles.
            lattice.cosAB = ibrav == 14 ? celldm[5] : celldm[3]
        }
        alat = lattice.a
    }

    // MARK: Cell

    private mutating func readCell() throws -> simd_double3x3 {
        if let ibrav, ibrav != 0 { return try lattice.vectors(ibrav: ibrav) }
        guard let card = cards.vectors else {
            // Edges and angles alone describe a triclinic cell.
            if hasEdges, lattice.b != 0, lattice.c != 0 { return try lattice.vectors(ibrav: 14) }
            throw TextProblem(reason: ibrav == nil ? "neither ibrav nor CELL_PARAMETERS is given"
                                                   : "ibrav = 0 needs CELL_PARAMETERS")
        }
        guard card.rows.count >= 3 else {
            throw TextProblem(reason: "CELL_PARAMETERS needs three vectors", line: card.line)
        }
        // Old headers are "CELL_PARAMETERS cubic" and "CELL_PARAMETERS hexagonal".
        let isOldStyle = card.names("CUBIC") || card.names("HEXAGONAL") || !card.options.contains(where: \.isLetter)
        let scale: Double
        if card.names("ANGSTROM") {
            scale = 1
        } else if card.names("BOHR") || (isOldStyle && alat == 0) {
            scale = QELattice.bohr
        } else if isOldStyle || (card.names("ALAT") && alat > 0) {
            scale = alat
        } else {
            throw TextProblem(reason: card.names("ALAT") ? "CELL_PARAMETERS in units of alat needs celldm(1) or A"
                                                         : "unknown unit of CELL_PARAMETERS", line: card.line)
        }
        let vectors = try card.rows.prefix(3).map { scale * (try $0.vector(from: 0)) }
        let cell = QELattice.cell(vectors[0], vectors[1], vectors[2])
        let box = simd_length(vectors[0]) * simd_length(vectors[1]) * simd_length(vectors[2])
        guard abs(cell.determinant) > 1e-6 * box else {
            throw TextProblem(reason: "the vectors of CELL_PARAMETERS lie in one plane", line: card.line)
        }
        if alat == 0 { alat = simd_length(vectors[0]) }
        return cell
    }

    // MARK: Atoms

    private struct Site {
        var label: String
        var position: SIMD3<Double>
    }

    private mutating func structure() throws -> LoadedScene {
        var out = LoadedScene()
        out.isCrystal = true
        out.title = input.text("title", of: "control") ?? ""
        let cell: simd_double3x3
        let sites: [Site]
        if let card = cards.positions {
            cell = try readCell()
            sites = try readSites(card, cell)
            out.notices = notices(card)
        } else if group == "input", let line = input.firstLine[group] {
            cell = try readCell()
            sites = try readOldStyleSites(after: line)
        } else {
            throw TextProblem(reason: "there are no ATOMIC_POSITIONS, so it is no input of Quantum ESPRESSO's pw.x")
        }
        let (a, b, c) = cell.columns
        out.cell = Cell(a: SIMD3<Float>(a), b: SIMD3<Float>(b), c: SIMD3<Float>(c))
        out.atoms = sites.map { site in
            Atom(coord: SIMD3<Float>(site.position), atomicNumber: Int(molenv_element_of_label(site.label)),
                 label: site.label)
        }
        return out
    }

    /// The atoms of ATOMIC_POSITIONS at Cartesian positions in Å.
    private func readSites(_ card: Card, _ cell: simd_double3x3) throws -> [Site] {
        let rows = card.rows.prefix(atomCount > 0 ? atomCount : Self.atomLimit)
        guard !rows.isEmpty, rows.count >= atomCount else {
            throw TextProblem(reason: "ATOMIC_POSITIONS lists \(rows.count) atoms, but nat is \(atomCount)", line: card.line)
        }
        if spaceGroup != nil, let row = rows.first(where: { $0.words.count < 4 }) {
            throw TextProblem(reason: "positions by Wyckoff letter are not supported; give x, y and z", line: row.line)
        }
        let sites = try rows.map { Site(label: String($0.words[0]), position: try $0.vector(from: 1)) }
        if let spaceGroup { return try expand(sites, spaceGroup, cell) }
        let scale: Double
        if card.names("CRYSTAL") {
            return sites.map { Site(label: $0.label, position: cell * $0.position) }
        } else if card.names("BOHR") {
            scale = QELattice.bohr
        } else if card.names("ANGSTROM") {
            scale = 1
        } else if card.names("ALAT") || !card.options.contains(where: \.isLetter) {
            scale = alat
        } else {
            throw TextProblem(reason: "unknown unit of ATOMIC_POSITIONS", line: card.line)
        }
        return sites.map { Site(label: $0.label, position: scale * $0.position) }
    }

    private func notices(_ card: Card) -> [String] {
        var notices: [String] = []
        if cards.images > 1 {
            notices.append("The file has \(cards.images) sets of ATOMIC_POSITIONS. The first one is shown.")
        }
        if atomCount > 0, card.rows.count > atomCount {
            notices.append("The file lists \(card.rows.count) atoms, but nat is \(atomCount). "
                + "Only the first \(atomCount) are shown, as Quantum ESPRESSO reads them.")
        }
        return notices
    }

    /// PWscf 1.x: "x y z type" for each atom, in units of alat, and a line that starts
    /// with the name in quotes for each type.
    private func readOldStyleSites(after namelist: Int) throws -> [Site] {
        var names: [String] = [], atoms: [(type: Int, position: SIMD3<Double>, line: Int)] = []
        let typeCount = try input.integer("ntyp", of: group) ?? 0
        for row in cards.rows where row.line > namelist {
            if row.words[0].first == "'" || row.words[0].first == "\"" {
                names.append(row.words[0].filter { $0 != "'" && $0 != "\"" })
            } else if atoms.count < atomCount {
                guard row.words.count > 3, let type = Int(row.words[3]), type > 0 else {
                    throw TextProblem(reason: "an atom needs x, y, z and the number of its type", line: row.line)
                }
                atoms.append((type, try row.vector(from: 0), row.line))
            }
            if atoms.count == atomCount, names.count >= typeCount { break }
        }
        guard !atoms.isEmpty, atoms.count == atomCount else {
            throw TextProblem(reason: "\(atoms.count) atoms follow the namelist &input, but nat is \(atomCount)")
        }
        return try atoms.map { atom in
            guard atom.type <= names.count else {
                throw TextProblem(reason: "the type \(atom.type) of this atom has no name", line: atom.line)
            }
            return Site(label: names[atom.type - 1], position: alat * atom.position)
        }
    }

    // MARK: Space group

    private func readSpaceGroup() throws -> SpaceGroup {
        guard let number = try input.integer("space_group", of: group) else {
            throw TextProblem(reason: "ATOMIC_POSITIONS crystal_sg needs space_group", line: cards.positions?.line ?? 0)
        }
        guard (1...230).contains(number) else {
            throw TextProblem(reason: "space_group = \(number) is not between 1 and 230")
        }
        let setting: String
        switch number {
        // The lattices ibrav = -13 and 13 are centred in the plane of a and b, or of a and c.
        case 3...15: setting = isUniqueB ? "b" : ([5, 8, 9, 12, 15].contains(number) ? "c2" : "c")
        case 146, 148, 155, 160, 161, 166, 167: setting = usesHexagonalAxes ? "H" : "R"
        default: setting = try input.integer("origin_choice", of: group) == 2 ? "2" : ""
        }
        return try SpaceGroup(number, setting: setting)
    }

    /// All atoms of the primitive cell, from the inequivalent ones on conventional axes.
    private func expand(_ sites: [Site], _ spaceGroup: SpaceGroup, _ cell: simd_double3x3) throws -> [Site] {
        let ibrav = self.ibrav ?? 0
        let axes = ibrav == 0 ? cell : try lattice.conventionalAxes(ibrav: ibrav, hexagonal: usesHexagonalAxes)
        guard spaceGroup.fits(axes: axes, cell: cell) else {
            throw TextProblem(reason: "the lattice with ibrav = \(ibrav) does not have space group \(spaceGroup.number)")
        }
        return sites.flatMap { site in
            spaceGroup.orbit(of: site.position, axes: axes, cell: cell).map {
                Site(label: site.label, position: cell * $0)
            }
        }
    }
}

private extension SpaceGroup {
    /// The lattice of Quantum ESPRESSO that goes with the group.
    func ibrav(uniqueB: Bool) -> Int {
        let isBodyCentred = centring.contains { simd_length($0 - 0.5) < 0.01 }
        let isPrimitive = centring.count == 1
        switch number {
        case ...2: return 14
        case ...15: return (isPrimitive ? 12 : 13) * (uniqueB ? -1 : 1)
        case ...74:
            if isPrimitive { return 8 }
            if centring.count == 4 { return 10 }
            // The remaining ones are centred in the plane of b and c, or of a and b.
            return isBodyCentred ? 11 : (centring.contains { $0.x > 0.4 } ? 9 : 91)
        case ...142: return isPrimitive ? 6 : 7
        case 146, 148, 155, 160, 161, 166, 167: return 5
        case ...194: return 4
        default: return isPrimitive ? 1 : (isBodyCentred ? 3 : 2)
        }
    }
}

// MARK: - Cards

/// The lines outside the namelists. A keyword and the lines after it are a card.
private struct Cards {
    private(set) var vectors: Card?
    private(set) var positions: Card?
    /// A path between two structures has several sets of positions.
    private(set) var images = 0
    /// The lines before the first card.
    private(set) var rows: [Row] = []

    private static let keywords: Set<String> = [
        "ATOMIC_SPECIES", "ATOMIC_POSITIONS", "K_POINTS", "ADDITIONAL_K_POINTS", "CELL_PARAMETERS", "CONSTRAINTS",
        "OCCUPATIONS", "ATOMIC_VELOCITIES", "ATOMIC_FORCES", "SOLVENTS", "HUBBARD", "TOTAL_CHARGE", "BEGIN",
        "BEGIN_PATH_INPUT", "END_PATH_INPUT", "BEGIN_ENGINE_INPUT", "END_ENGINE_INPUT", "BEGIN_POSITIONS",
        "END_POSITIONS", "FIRST_IMAGE", "INTERMEDIATE_IMAGE", "LAST_IMAGE", "END"
    ]

    /// Blank lines and comments do not count.
    init(_ lines: [(text: Substring, number: Int)]) {
        var card: Card?
        for (text, number) in lines {
            let content = text.prefix { $0 != "!" && $0 != "#" }
            let words = content.words
            guard let first = words.first else { continue }
            let keyword = first.uppercased().prefix { $0.isLetter || $0 == "_" }
            if Self.keywords.contains(String(keyword)) {
                finish(card)
                let options = content.drop { $0.isWhitespace }.dropFirst(keyword.count).uppercased()
                card = Card(keyword: String(keyword), options: options, line: number)
            } else if card == nil {
                rows.append(Row(words: words, line: number))
            } else {
                card?.rows.append(Row(words: words, line: number))
            }
        }
        finish(card)
    }

    private mutating func finish(_ card: Card?) {
        switch card?.keyword {
        case "CELL_PARAMETERS": vectors = vectors ?? card
        case "ATOMIC_POSITIONS":
            images += 1
            positions = positions ?? card
        default: break
        }
    }
}

private struct Card {
    var keyword: String
    /// What follows the keyword, in capitals: "(ANGSTROM)", "{ANGSTROM}" or "ANGSTROM".
    var options: String
    var line: Int
    var rows: [Row] = []

    func names(_ unit: String) -> Bool { options.contains(unit) }
}

private struct Row {
    var words: [Substring]
    var line: Int

    /// Three numbers, or arithmetic in their place.
    func vector(from first: Int) throws -> SIMD3<Double> {
        guard words.count >= first + 3 else {
            throw TextProblem(reason: "three numbers are expected here", line: line)
        }
        let values = try words[first..<first + 3].map { word -> Double in
            guard let value = Arithmetic.value(word) else {
                throw TextProblem(reason: "this is no number: \(word)", line: line)
            }
            return value
        }
        return SIMD3(values[0], values[1], values[2])
    }
}
