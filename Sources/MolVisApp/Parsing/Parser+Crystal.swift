import Foundation
import simd

/// Loader for the geometry input of the CRYSTAL program (`.r1`):
///
///     title
///     CRYSTAL            or SLAB, POLYMER, MOLECULE, which have no flags
///     0 0 0              flags: group as a symbol, rhombohedral axes, choice of the origin
///     225                space group
///     4.21               the lattice constants that the group leaves free
///     2                  atoms of the asymmetric unit, each with atomic number and position
///     12 0.  0.  0.
///     8  0.5 0.5 0.5
///     SLAB               keywords that change the structure, with lines of their own
///     1 0 0
///     1 5
///     END
///
/// Positions are fractions along periodic axes and in Å along the others.
extension Parser {
    static func loadCRYSTAL(_ url: URL) throws -> LoadedScene {
        var reader = CrystalInputReader(url: url, lines: try readCappedText(url).components(separatedBy: "\n"))
        return try reader.read()
    }
}

private struct CrystalInputReader {
    /// Free space beside a slab or polymer, in Å.
    private static let margin: Float = 10
    /// Keywords that only print something.
    private static let silentKeywords: Set<String> = [
        "EXTPRT", "COORPRT", "STRUCPRT", "PARAMPRT", "CIFPRT", "SYMMOPS", "TESTGEOM", "PRINTOUT"
    ]

    let url: URL
    let lines: [String]
    /// Index of the line to read next.
    private var next = 0

    private var atoms: [Atom] = []
    /// For each atom the index of the atom in the file that it comes from.
    private var origins: [Int] = []
    private var cell = Cell(a: .zero, b: .zero, c: .zero)
    private var periodicDim = 3
    /// The vectors of the primitive cell in units of `cell`, as columns. SLAB and SUPERCEL refer to them.
    private var primitive = matrix_identity_double3x3
    private var completeness = SymmetryInputCompleteness.complete
    private var notices: [String] = []

    init(url: URL, lines: [String]) {
        self.url = url
        self.lines = lines
    }

    mutating func read() throws -> LoadedScene {
        _ = try line("title")
        let kind = try line("kind of structure").trimmingCharacters(in: .whitespaces).uppercased()
        switch kind {
        case "CRYSTAL": try readCrystal()
        case "SLAB": try readSlab()
        case "POLYMER": try readPolymer()
        case "MOLECULE": try readMolecule()
        default: throw failure("'\(kind.prefix(20))' is not CRYSTAL, SLAB, POLYMER or MOLECULE")
        }
        try readKeywords()

        var loaded = LoadedScene()
        loaded.title = url.lastPathComponent
        loaded.atoms = atoms
        loaded.isCrystal = periodicDim > 0
        loaded.periodicDim = periodicDim
        loaded.cell = periodicDim > 0 ? cell : nil
        loaded.symmetryInputCompleteness = completeness
        loaded.notices = notices
        return loaded
    }

    // MARK: Structures

    private mutating func readCrystal() throws {
        let flags = try integers(3, "the three flags of the space group")
        let hasRhombohedralAxes = flags[1] == 1
        let setting = try readSpaceGroup(hasRhombohedralAxes: hasRhombohedralAxes, origin: flags[2])
        if flags[2] > 1 {
            _ = try integers(3, "the shift of the origin")
            notices.append("The shift of the origin in the file is not supported and not applied.")
        }
        cell = try readCell(setting, hasRhombohedralAxes: hasRhombohedralAxes)
        primitive = setting.primitiveVectors
        var sites = try readSites()
        if hasRhombohedralAxes, setting.choice == "H" {
            // Three times the volume, with the threefold axis along c.
            for index in sites.indices {
                let p = sites[index].position
                sites[index].position = SIMD3(2 * p.x - p.y - p.z, p.x + p.y - 2 * p.z, p.x + p.y + p.z) / 3
            }
        }
        try expand(sites, setting.operations)
    }

    private mutating func readSpaceGroup(hasRhombohedralAxes: Bool, origin: Int) throws -> SpaceGroupSetting {
        let text = try line("space group").trimmingCharacters(in: .whitespaces)
        let candidates = Int(text).map { number in SpaceGroupSetting.all.filter { $0.number == number } }
            ?? SpaceGroupSetting.named(text)
        guard !candidates.isEmpty else { throw failure("'\(text)' is not a space group") }
        // CRYSTAL takes the second origin of the International Tables unless told otherwise.
        // Rhombohedral lattices are shown in their hexagonal cell.
        let choices = ["H", origin == 1 ? "1" : "2", "", "b", "b1"]
        return choices.lazy.compactMap { choice in candidates.first { $0.choice == choice } }.first ?? candidates[0]
    }

    private mutating func readCell(_ setting: SpaceGroupSetting, hasRhombohedralAxes: Bool) throws -> Cell {
        func constants(_ count: Int) throws -> [Double] { try numbers(count, "the lattice constants") }
        switch setting.number {
        case 1...2:
            let c = try constants(6)
            return try makeCell([c[0], c[1], c[2]], [c[3], c[4], c[5]])
        case 3...15:
            // The angle that is free belongs to the axis of the setting, "b1" or "-c2".
            let c = try constants(4)
            let axis = ["a", "b", "c"].firstIndex { setting.choice.contains($0) } ?? 1
            var angles = [90.0, 90.0, 90.0]
            angles[axis] = c[3]
            return try makeCell([c[0], c[1], c[2]], angles)
        case 16...74:
            return try makeCell(try constants(3), [90, 90, 90])
        case 75...142:
            let c = try constants(2)
            return try makeCell([c[0], c[0], c[1]], [90, 90, 90])
        case 143...194:
            var c = try constants(2)
            if hasRhombohedralAxes, setting.choice == "H" {
                let half = c[1] * .pi / 360
                let height = 3 * (1 + 2 * cos(2 * half))
                guard half > 0, height > 0 else { throw failure("the angle \(c[1]) does not make a rhombohedral cell") }
                c = [2 * c[0] * sin(half), c[0] * height.squareRoot()]
            }
            return try makeCell([c[0], c[0], c[1]], [90, 90, 120])
        default:
            let c = try constants(1)
            return try makeCell([c[0], c[0], c[0]], [90, 90, 90])
        }
    }

    /// Layer groups have no symbols here, only numbers.
    private mutating func readSlab() throws {
        let number = try integers(1, "the layer group")[0]
        guard (1...80).contains(number), let setting = SpaceGroupSetting.layers.first(where: { $0.number == number }) else {
            throw failure("\(number) is not a layer group, which are 1 to 80")
        }
        let lengths: [Double]
        var gamma = 90.0
        switch number {
        case 1...7:
            let c = try numbers(3, "the lattice constants")
            lengths = [c[0], c[1]]
            gamma = c[2]
        case 8...48:
            lengths = try numbers(2, "the lattice constants")
        default:
            let a = try numbers(1, "the lattice constant")[0]
            lengths = [a, a]
            if number > 64 { gamma = 120 }
        }
        periodicDim = 2
        var sites = try readSites()
        // The atoms may be on both sides of the plane z = 0.
        let height = 2 * (sites.map { abs($0.position.z) }.max() ?? 0) + Double(Self.margin)
        for index in sites.indices { sites[index].position.z /= height }
        cell = try makeCell(lengths + [height], [90, 90, gamma])
        try expand(sites, setting.operations)
    }

    private mutating func readPolymer() throws {
        let group = try integers(1, "the rod group")[0]
        let period = try numbers(1, "the period")[0]
        periodicDim = 1
        let sites = try readSites()
        let width = 2 * (sites.map { max(abs($0.position.y), abs($0.position.z)) }.max() ?? 0) + Double(Self.margin)
        cell = try makeCell([period, width, width], [90, 90, 90])
        keep(sites.map { site in
            var site = site
            site.position.x *= period
            return site
        }, group: group, "rod group")
    }

    private mutating func readMolecule() throws {
        let group = try integers(1, "the point group")[0]
        periodicDim = 0
        keep(try readSites(), group: group, "point group")
    }

    /// Takes atoms as they are in the file, for groups whose operations are not at hand.
    private mutating func keep(_ sites: [SymmetryExpansion.Site], group: Int, _ kind: String) {
        atoms = sites.map { Atom(coord: SIMD3<Float>($0.position), atomicNumber: $0.atomicNumber, label: $0.label) }
        origins = Array(sites.indices)
        guard group != 1 else { return }
        completeness = .asymmetricUnit
        notices.append("Only the atoms listed in the file are shown: the operations of \(kind) \(group) are not supported.")
    }

    private mutating func expand(_ sites: [SymmetryExpansion.Site], _ operations: [SymmetryOperation]) throws {
        let expansion = SymmetryExpansion(operations: operations, cell: cell, periodicDim: periodicDim)
        guard let expanded = expansion.expand(sites) else { throw failure("the group makes more than 500,000 atoms") }
        atoms = expanded.atoms
        origins = expanded.origins
    }

    private mutating func readSites() throws -> [SymmetryExpansion.Site] {
        let count = try integers(1, "the number of atoms")[0]
        guard (1...Scene.superCellAtomCap).contains(count) else { throw failure("\(count) is not a number of atoms") }
        var sites: [SymmetryExpansion.Site] = []
        while sites.count < count {
            let words = Self.words(try line("atom \(sites.count + 1) of \(count)"))
            let position = words.dropFirst().prefix(3).compactMap { Double($0) }
            guard let number = words.first.flatMap({ Int($0) }), number > 0, position.count == 3,
                  position.allSatisfy({ abs($0) < 1e6 }) else {
                throw failure("an atom needs an atomic number and three coordinates")
            }
            // 106 or 206 are carbon with a second basis set or a pseudopotential.
            let atomicNumber = number < 100 ? number : number % 100
            sites.append(SymmetryExpansion.Site(position: SIMD3(position[0], position[1], position[2]),
                                                atomicNumber: atomicNumber, label: ElementTable.symbol(atomicNumber)))
        }
        return sites
    }

    // MARK: Keywords

    private mutating func readKeywords() throws {
        var ignored: [String] = []
        while next < lines.count {
            let keyword = lines[next].trimmingCharacters(in: .whitespaces).uppercased()
            next += 1
            // Basis sets and the like follow after the end of the geometry.
            if keyword.hasPrefix("END") || keyword.hasPrefix("STOP") { break }
            switch keyword {
            case "SLAB", "SLABCUT": try cutSlab()
            // CRYSTAL compares eight letters, so that the word may be complete.
            case "SUPERCEL", "SUPERCELL": try repeatCell(of: primitive)
            case "SUPERCON": try repeatCell(of: matrix_identity_double3x3)
            case "CLUSTER": try cutCluster()
            default:
                // Numbers belong to a keyword that is not known.
                guard keyword.first?.isLetter == true, !Self.silentKeywords.contains(keyword) else { continue }
                ignored.append(String(keyword.prefix(12)))
            }
        }
        guard !ignored.isEmpty else { return }
        notices.append("The file also asks for \(ignored.prefix(5).joined(separator: ", ")), which is not supported and not applied.")
    }

    /// Miller indices of the surface, then the label of the atom at the top and the number of layers.
    private mutating func cutSlab() throws {
        let miller = try integers(3, "the Miller indices")
        let surface = try integers(2, "the surface atom and the number of layers")
        guard periodicDim == 3 else { throw failure("SLAB needs a crystal") }
        // The same planes in the primitive lattice, whose vectors are halves and thirds.
        let indices = SIMD3(Double(miller[0]), Double(miller[1]), Double(miller[2]))
        let scaled = 6 * (primitive.transpose * indices)
        guard miller.allSatisfy({ abs($0) <= SurfaceCellBuilder.maxMillerIndex }) else {
            throw failure("the Miller indices are too large")
        }
        try changeCell(to: primitive)
        let top = surfaceSite(surface[0])
        // The builder keeps labels, so they can carry the origin of each atom.
        let tagged = zip(atoms, origins).map { Atom(coord: $0.coord, atomicNumber: $0.atomicNumber, label: String($1)) }
        var request = SurfaceCellRequest(h: Int(scaled.x.rounded()), k: Int(scaled.y.rounded()), l: Int(scaled.z.rounded()),
                                         layers: surface[1], vacuum: Self.margin)
        var slab = try buildSlab(tagged, request)
        // Go up plane by plane until the wanted atom is at the top.
        let first = slab
        while !hasOnTop(slab, top), request.termination < min(200, slab.planeCount - request.layers) {
            request.termination += 1
            slab = try buildSlab(tagged, request)
        }
        if !hasOnTop(slab, top) { slab = first }
        let labels = Dictionary(zip(origins.map(String.init), atoms.map(\.label)), uniquingKeysWith: { first, _ in first })
        atoms = slab.atoms.map { Atom(coord: $0.coord, atomicNumber: $0.atomicNumber, label: labels[$0.label] ?? "") }
        origins = slab.atoms.map { Int($0.label) ?? 0 }
        cell = slab.cell
        periodicDim = 2
    }

    private func buildSlab(_ atoms: [Atom], _ request: SurfaceCellRequest) throws -> SurfaceCellResult {
        switch SurfaceCellBuilder.build(atoms: atoms, cell: cell, request: request) {
        case .success(let slab): return slab
        case .failure(let error): throw failure("the slab cannot be cut: \(error)")
        }
    }

    /// CRYSTAL numbers the atoms of the primitive cell site by site.
    private func surfaceSite(_ label: Int) -> String {
        let sorted = origins.sorted()
        return String(sorted.indices.contains(label - 1) ? sorted[label - 1] : 0)
    }

    private func hasOnTop(_ slab: SurfaceCellResult, _ site: String) -> Bool {
        let top = slab.atoms.map(\.coord.z).max() ?? 0
        return slab.atoms.contains { $0.coord.z > top - 0.01 && $0.label == site }
    }

    /// A matrix with a row of factors for each vector of the new cell.
    private mutating func repeatCell(of vectors: simd_double3x3) throws {
        guard periodicDim > 0 else { throw failure("SUPERCEL needs a periodic structure") }
        let factors = try numbers(periodicDim * periodicDim, "the matrix of the supercell")
        guard factors.allSatisfy({ abs($0) <= 1000 }) else { throw failure("the supercell is too large") }
        var matrix = matrix_identity_double3x3
        for row in 0..<periodicDim {
            for column in 0..<periodicDim { matrix[row][column] = factors[row * periodicDim + column] }
        }
        try changeCell(to: vectors * matrix)
    }

    /// Exchanges the cell for one with other vectors, which are the columns in units of the old
    /// cell, and collects its atoms.
    private mutating func changeCell(to vectors: simd_double3x3) throws {
        let volume = abs(vectors.determinant)
        guard volume > 1e-6 else { throw failure("the vectors of the new cell are in one plane") }
        // The old cells that the new one may touch.
        var low = SIMD3<Double>(), high = SIMD3<Double>()
        for corner in 0..<8 {
            let sum = vectors * SIMD3(Double(corner & 1), Double(corner >> 1 & 1), Double(corner >> 2))
            low = simd_min(low, sum)
            high = simd_max(high, sum)
        }
        let ranges = (0..<3).map { $0 < periodicDim ? Int(low[$0].rounded(.down)) - 1...Int(high[$0].rounded(.up)) : 0...0 }
        let steps = Double(ranges[0].count) * Double(ranges[1].count) * Double(ranges[2].count) * Double(atoms.count)
        guard volume * Double(atoms.count) < Double(Scene.superCellAtomCap) + 0.5, steps < 5e7 else {
            throw failure("the supercell has more than 500,000 atoms")
        }
        let basis = simd_double3x3(SIMD3(cell.a), SIMD3(cell.b), SIMD3(cell.c))
        let fractions = atoms.map { basis.inverse * SIMD3<Double>($0.coord) }
        let toNew = vectors.inverse
        var newAtoms: [Atom] = [], newOrigins: [Int] = []
        for i in ranges[0] {
            for j in ranges[1] {
                for k in ranges[2] {
                    for (index, fraction) in fractions.enumerated() {
                        let position = fraction + SIMD3(Double(i), Double(j), Double(k))
                        let inside = toNew * position
                        guard (0..<periodicDim).allSatisfy({ inside[$0] > -1e-5 && inside[$0] < 1 - 1e-5 }) else { continue }
                        newAtoms.append(Atom(coord: SIMD3<Float>(basis * position),
                                             atomicNumber: atoms[index].atomicNumber, label: atoms[index].label))
                        newOrigins.append(origins[index])
                    }
                }
            }
        }
        atoms = newAtoms
        origins = newOrigins
        let columns = basis * vectors
        cell = Cell(a: SIMD3<Float>(columns[0]), b: SIMD3<Float>(columns[1]), c: SIMD3<Float>(columns[2]))
        primitive = matrix_identity_double3x3
    }

    /// The atoms around a point: position of the centre, number of shells of neighbours and
    /// radius; then lines for the hydrogen atoms that CRYSTAL adds at the border.
    private mutating func cutCluster() throws {
        let data = try numbers(5, "the centre, the shells and the radius of the cluster")
        let coordination = try integers(2, "the coordination of the cluster")
        for _ in 0..<max(0, coordination[1]) { _ = try line("coordination of an atom") }
        let border = try integers(1, "the number of atoms at the border")[0]
        for _ in 0..<max(0, border) { _ = try line("atom at the border") }
        guard periodicDim > 0 else { throw failure("CLUSTER needs a periodic structure") }
        let centre = SIMD3(data[0], data[1], data[2])
        let radius = data[4]
        let basis = simd_double3x3(SIMD3(cell.a), SIMD3(cell.b), SIMD3(cell.c))
        let rows = basis.inverse.transpose
        let middle = basis.inverse * centre
        guard radius > 0, radius < 1000, middle.x.magnitude + middle.y.magnitude + middle.z.magnitude < 1e6 else {
            throw failure("the cluster needs a radius and a centre in or near the cell")
        }
        let ranges = (0..<3).map { axis -> ClosedRange<Int> in
            guard axis < periodicDim else { return 0...0 }
            let reach = radius * simd_length(rows[axis])
            return Int((middle[axis] - reach).rounded(.down)) - 1...Int((middle[axis] + reach).rounded(.up)) + 1
        }
        let steps = Double(ranges[0].count) * Double(ranges[1].count) * Double(ranges[2].count) * Double(atoms.count)
        guard steps < 5e7 else { throw failure("the cluster is too large") }
        var found: [(distance: Double, atom: Atom)] = []
        for i in ranges[0] {
            for j in ranges[1] {
                for k in ranges[2] {
                    let shift = basis * SIMD3(Double(i), Double(j), Double(k))
                    for atom in atoms {
                        let position = SIMD3<Double>(atom.coord) + shift
                        let distance = simd_length(position - centre)
                        guard distance <= radius else { continue }
                        found.append((distance, Atom(coord: SIMD3<Float>(position), atomicNumber: atom.atomicNumber, label: atom.label)))
                    }
                }
            }
        }
        found.sort { $0.distance < $1.distance }
        // The centre is no shell of neighbours.
        var shells = 0.0
        var last = 0.0
        atoms = found.prefix { entry in
            if entry.distance > last + 0.01 {
                shells += 1
                last = entry.distance
            }
            return shells <= data[3]
        }.map(\.atom)
        guard !atoms.isEmpty else { throw failure("no atom is within \(radius) Å of the centre of the cluster") }
        origins = Array(atoms.indices)
        periodicDim = 0
        notices.append("The cluster is a sphere of \(data[4]) Å without the atoms that CRYSTAL adds at its border.")
    }

    // MARK: Text

    private mutating func line(_ content: String) throws -> String {
        guard next < lines.count else { throw failure("the file ends before the \(content)") }
        next += 1
        return lines[next - 1]
    }

    /// Reads numbers that may continue on further lines. What follows them on the last line is a comment.
    private mutating func numbers(_ count: Int, _ content: String) throws -> [Double] {
        var result: [Double] = []
        while result.count < count {
            guard next < lines.count else { throw failure("the file ends before \(content)") }
            let words = Self.words(lines[next])
            next += 1
            let values = words.prefix(count - result.count).compactMap { Double($0) }
            guard !values.isEmpty || words.isEmpty, values.allSatisfy(\.isFinite) else {
                throw failure("\(content) should be here")
            }
            result += values
        }
        return result
    }

    private mutating func integers(_ count: Int, _ content: String) throws -> [Int] {
        try numbers(count, content).map { number in
            guard let integer = Int(exactly: number) else { throw failure("\(content) should be whole numbers") }
            return integer
        }
    }

    private static func words(_ line: String) -> [Substring] {
        line.split(whereSeparator: { $0 == " " || $0 == "\t" })
    }

    private func makeCell(_ lengths: [Double], _ angles: [Double]) throws -> Cell {
        let numbers = (lengths + angles).map(Float.init)
        let cell = Cell.fromLattice(a: numbers[0], b: numbers[1], c: numbers[2],
                                    alpha: numbers[3], beta: numbers[4], gamma: numbers[5])
        guard cell.isFinite, simd_length(cell.a) > 0, numbers.prefix(3).allSatisfy({ (0.1...1e6).contains($0) }) else {
            throw failure("the lattice constants do not make a cell")
        }
        return cell
    }

    private func failure(_ reason: String) -> ParseError {
        .parse(path: url.path, line: next, reason: reason)
    }
}

private extension SpaceGroupSetting {
    /// Vectors of the primitive cell in units of the conventional one, as columns.
    var primitiveVectors: simd_double3x3 {
        switch centring {
        case "F": return simd_double3x3([0, 0.5, 0.5], [0.5, 0, 0.5], [0.5, 0.5, 0])
        case "I": return simd_double3x3([-0.5, 0.5, 0.5], [0.5, -0.5, 0.5], [0.5, 0.5, -0.5])
        case "A": return simd_double3x3([1, 0, 0], [0, 0.5, 0.5], [0, -0.5, 0.5])
        case "B": return simd_double3x3([0.5, 0, 0.5], [0, 1, 0], [-0.5, 0, 0.5])
        case "C": return simd_double3x3([0.5, 0.5, 0], [-0.5, 0.5, 0], [0, 0, 1])
        case "R" where choice != "R":
            let third = 1.0 / 3
            return simd_double3x3([2 * third, third, third], [-third, third, third], [-third, -2 * third, third])
        default: return matrix_identity_double3x3
        }
    }
}
