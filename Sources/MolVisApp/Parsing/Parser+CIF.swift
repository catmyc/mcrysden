import Foundation
import simd

/// CIF loader. It reads the first block with atoms and makes the atoms of the whole cell from
/// the symmetry operations of the file, or from the space group that it names.
extension Parser {
    static func loadCIF(_ url: URL) throws -> LoadedScene {
        let document = CIFDocument(try readCappedText(url)) { name in
            name.hasPrefix("_atom_site_") || CIFReader.operationNames.contains(name)
        }
        guard let block = document.blocks.first(where: { !CIFReader(url: url, document: document, block: $0).atomLoops.isEmpty }) else {
            throw ParseError.io(path: url.path, reason: "the file has no positions of atoms")
        }
        return try CIFReader(url: url, document: document, block: block).read()
    }
}

private struct CIFReader {
    static let operationNames = ["_space_group_symop_operation_xyz", "_symmetry_equiv_pos_as_xyz"]
    /// Larger numbers are no positions in a crystal, and would not fit the grid of the expansion.
    private static let largestCoordinate = 1e6

    let url: URL
    let document: CIFDocument
    let block: CIFDocument.Block

    /// Loops with coordinates. The other loops on atoms hold thermal ellipsoids and the like.
    var atomLoops: [CIFDocument.Loop] {
        block.loops.filter { ($0.column("_atom_site_fract_x") ?? $0.column("_atom_site_cartn_x")) != nil && $0.rowCount > 0 }
    }

    func read() throws -> LoadedScene {
        var loaded = LoadedScene()
        loaded.title = block.name.isEmpty ? url.lastPathComponent : block.name
        let cell = try readCell()
        loaded.cell = cell
        loaded.isCrystal = cell != nil
        loaded.periodicDim = cell == nil ? 0 : 3
        // Without a statement about the symmetry nobody knows whether atoms are missing.
        loaded.symmetryInputCompleteness = .unknown

        let sites = try atomLoops.flatMap(readSites)
        guard !sites.isEmpty else { throw failure("the file has no positions of atoms") }
        let fractional = sites.filter(\.isFractional).map(\.site)
        // Cartesian positions are usual for large molecules, where only the asymmetric unit is of interest.
        loaded.atoms = sites.filter { !$0.isFractional }.map { atom(at: $0.site.position, $0.site) }
        guard !fractional.isEmpty else { return loaded }
        guard let cell else { throw failure("the positions are fractions of a cell, but the file does not give its lengths") }
        do {
            if let operations = try readOperations(cell) {
                guard let expanded = SymmetryExpansion(operations: operations, cell: cell).expand(fractional) else {
                    throw failure("the symmetry operations make more than 500,000 atoms")
                }
                loaded.atoms += expanded.atoms
                loaded.symmetryInputCompleteness = .complete
                return loaded
            }
        } catch let problem as SymmetryProblem {
            loaded.symmetryInputCompleteness = .asymmetricUnit
            loaded.notices.append("Only the atoms listed in the file are shown, because \(problem.reason).")
        }
        let basis = simd_double3x3(SIMD3(cell.a), SIMD3(cell.b), SIMD3(cell.c))
        loaded.atoms += fractional.map { atom(at: basis * $0.position, $0) }
        return loaded
    }

    private func atom(at position: SIMD3<Double>, _ site: SymmetryExpansion.Site) -> Atom {
        Atom(coord: SIMD3<Float>(position), atomicNumber: site.atomicNumber, label: site.label)
    }

    // MARK: Cell

    /// nil for a molecule.
    private func readCell() throws -> Cell? {
        let lengths = ["a", "b", "c"].compactMap { document.number(block.items["_cell_length_\($0)"]) }
        guard lengths.count == 3 else { return nil }
        // Structures without a crystal have a cell of 1 Å in the macromolecular dictionary.
        if lengths == [1, 1, 1] { return nil }
        // An angle that is not given is 90 degrees.
        let angles = ["alpha", "beta", "gamma"].map { document.number(block.items["_cell_angle_\($0)"]) ?? 90 }
        let numbers = (lengths + angles).map(Float.init)
        let cell = Cell.fromLattice(a: numbers[0], b: numbers[1], c: numbers[2],
                                    alpha: numbers[3], beta: numbers[4], gamma: numbers[5])
        guard cell.isFinite, simd_length(cell.a) > 0 else {
            throw failure("the lengths and angles do not make a cell")
        }
        return cell
    }

    // MARK: Atoms

    private func readSites(_ loop: CIFDocument.Loop) throws -> [(site: SymmetryExpansion.Site, isFractional: Bool)] {
        let axes = ["x", "y", "z"]
        let fractions = axes.compactMap { loop.column("_atom_site_fract_\($0)") }
        let isFractional = fractions.count == 3
        let columns = isFractional ? fractions : axes.compactMap { loop.column("_atom_site_cartn_\($0)") }
        guard columns.count == 3 else { throw failure("the positions of the atoms lack a coordinate") }
        let symbolColumn = loop.column("_atom_site_type_symbol")
        let labelColumn = loop.column("_atom_site_label", "_atom_site_label_atom_id", "_atom_site_id")
        let kindColumn = loop.column("_atom_site_calc_flag")
        var elements: [String: Int] = [:]
        var result: [(site: SymmetryExpansion.Site, isFractional: Bool)] = []
        result.reserveCapacity(loop.rowCount)
        for row in 0..<loop.rowCount {
            // Dummy atoms mark centres of rings and the like.
            if let kindColumn, document.text(loop.value(row, kindColumn)) == "dum" { continue }
            let values = columns.map { loop.value(row, $0) }
            let numbers = values.compactMap { document.number($0) }
            guard numbers.count == 3, numbers.allSatisfy({ abs($0) < Self.largestCoordinate }) else {
                // An atom may be listed without a position.
                if values.contains(where: { document.text($0) == nil }) { continue }
                throw failure("an atom has a coordinate that is no number", line: document.line(of: values[0]))
            }
            let name = symbolColumn.flatMap { document.text(loop.value(row, $0)) }
                ?? labelColumn.flatMap { document.text(loop.value(row, $0)) } ?? ""
            let atomicNumber = elements[name] ?? Self.element(name)
            elements[name] = atomicNumber
            let label = atomicNumber > 0 ? ElementTable.symbol(atomicNumber) : name
            let site = SymmetryExpansion.Site(position: SIMD3(numbers[0], numbers[1], numbers[2]),
                                              atomicNumber: atomicNumber, label: label)
            result.append((site, isFractional))
        }
        return result
    }

    /// The element at the start of a type or label such as "Fe3+", "O2-", "Cl1" or "OW".
    private static func element(_ name: String) -> Int {
        let letters = name.drop { !$0.isLetter }.prefix { $0.isLetter }
        let number = ElementTable.atomicNumber(String(letters.prefix(2)))
        if number > 0 { return number }
        let first = letters.prefix(1).uppercased()
        return first == "D" || first == "T" ? 1 : ElementTable.atomicNumber(first)
    }

    // MARK: Symmetry

    /// Why the symmetry of a file cannot be applied.
    private struct SymmetryProblem: Error {
        var reason: String
    }

    /// The operations of the file or, if it lists none, of the space group that it names. nil if
    /// it does not mention the symmetry.
    private func readOperations(_ cell: Cell) throws -> [SymmetryOperation]? {
        var operations = try listedOperations()
        if operations.isEmpty {
            guard let setting = try namedSetting(cell) else { return nil }
            return setting.operations
        }
        guard operations.allSatisfy({ $0.mismatch(with: cell) < 0.02 }) else {
            throw SymmetryProblem(reason: "the symmetry operations do not fit the cell")
        }
        // The atoms of the file belong to the structure even if the list forgets "x,y,z".
        operations.insert(.identity, at: 0)
        return operations
    }

    private func listedOperations() throws -> [SymmetryOperation] {
        var values = Self.operationNames.compactMap { block.items[$0] }
        for loop in block.loops {
            guard let column = Self.operationNames.compactMap({ loop.column($0) }).first else { continue }
            values += (0..<loop.rowCount).map { loop.value($0, column) }
        }
        return try values.compactMap { value in
            guard let text = document.text(value) else { return nil }
            guard let operation = SymmetryOperation(text) else {
                throw SymmetryProblem(reason: "'\(text)' is not a symmetry operation")
            }
            return operation
        }
    }

    /// The setting of the space group that the file names. Its operations must fit the cell, and
    /// it must be the only one that is possible.
    private func namedSetting(_ cell: Cell) throws -> SpaceGroupSetting? {
        func item(_ names: String...) -> String? {
            names.lazy.compactMap { document.text(block.items[$0]) }.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }
        let hall = item("_space_group_name_hall", "_symmetry_space_group_name_hall")
        let name = item("_space_group_name_h-m_alt", "_symmetry_space_group_name_h-m", "_space_group_name_h-m",
                        "_space_group_name_h-m_full", "_symmetry_space_group_name_h-m_full")
        let number = item("_space_group_it_number", "_symmetry_int_tables_number").flatMap { Int($0) }
        let code = item("_space_group_it_coordinate_system_code")
        guard hall != nil || name != nil || number != nil else { return nil }

        if let hall {
            let words = hall.lowercased().split(whereSeparator: { $0 == " " || $0 == "_" }).joined(separator: " ")
            if let setting = SpaceGroupSetting.all.first(where: { $0.hallSymbol == words }),
               setting.mismatch(with: cell) < 0.02 { return setting }
        }
        let (symbol, suffix) = Self.split(name ?? "")
        let title = name ?? number.map { "number \($0)" } ?? hall ?? ""
        var candidates = symbol.isEmpty ? [] : SpaceGroupSetting.named(symbol)
        if let number, (1...230).contains(number) {
            if candidates.isEmpty { candidates = SpaceGroupSetting.all }
            candidates = candidates.filter { $0.number == number }
            guard !candidates.isEmpty else {
                throw SymmetryProblem(reason: "it names the space group \(title), whose number is not \(number)")
            }
        }
        guard !candidates.isEmpty else {
            throw SymmetryProblem(reason: "its space group \(title) is unknown")
        }
        if let choice = suffix ?? code.map(Self.choice) {
            let chosen = candidates.filter { $0.choice.lowercased() == choice }
            if !chosen.isEmpty { candidates = chosen }
        }
        candidates = Self.fitting(candidates, cell)
        guard !candidates.isEmpty else {
            throw SymmetryProblem(reason: "the cell does not have the symmetry of its space group \(title)")
        }
        // A symbol without further words means the standard setting, a monoclinic one the axis b.
        if candidates.count > 1, !symbol.isEmpty {
            let standard = candidates.filter { setting in
                setting.choice.isEmpty || (3...15).contains(setting.number) && setting.choice.contains("b")
            }
            if standard.count == 1 { candidates = standard }
        }
        guard candidates.count == 1 else {
            let origins = candidates.allSatisfy { ["1", "2"].contains($0.choice) }
            throw SymmetryProblem(reason: "its space group \(title) has several "
                + (origins ? "origins" : "settings") + " and the file does not say which one it uses")
        }
        return candidates[0]
    }

    /// The settings that leave the cell as it is, compared to the one that does so best: angles
    /// near 90 degrees must not make a monoclinic axis ambiguous.
    private static func fitting(_ settings: [SpaceGroupSetting], _ cell: Cell) -> [SpaceGroupSetting] {
        let mismatches = settings.map { $0.mismatch(with: cell) }
        guard let least = mismatches.min(), least < 0.02 else { return [] }
        return zip(settings, mismatches).filter { $0.1 <= least + 1e-4 }.map(\.0)
    }

    /// Separates the choice of axes or origin from a symbol: "F d -3 m :2", "R -3 m H", and
    /// "F d -3 m Z" or "S" for origin 2 or 1 in the ICSD.
    private static func split(_ name: String) -> (symbol: String, choice: String?) {
        if let colon = name.firstIndex(of: ":") {
            return (String(name[..<colon]), choice(String(name[name.index(after: colon)...])))
        }
        var words = name.split(separator: " ")
        if words.count > 1, let last = words.last, let choice = ["H": "h", "R": "r", "S": "1", "Z": "2"][last] {
            words.removeLast()
            return (words.joined(separator: " "), choice)
        }
        return (name, nil)
    }

    /// The International Tables write "abc" for axes that are not permuted.
    private static func choice(_ code: String) -> String {
        code.lowercased().replacingOccurrences(of: "abc", with: "").trimmingCharacters(in: .whitespaces)
    }

    private func failure(_ reason: String, line: Int = 0) -> ParseError {
        .parse(path: url.path, line: line, reason: reason)
    }
}

private extension SpaceGroupSetting {
    func mismatch(with cell: Cell) -> Double {
        operations.map { $0.mismatch(with: cell) }.max() ?? .infinity
    }
}

extension SymmetryOperation {
    /// Reads "-x+1/2, y, x-z" and other usual spellings.
    init?(_ text: String) {
        let parts = text.lowercased().filter { !$0.isWhitespace }.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var rows: [SIMD3<Double>] = []
        var shift = SIMD3<Double>()
        for (index, part) in parts.enumerated() {
            guard let (row, constant) = Self.expression(part) else { return nil }
            rows.append(row)
            shift[index] = constant
        }
        let rotation = simd_double3x3(rows: rows)
        guard abs(abs(rotation.determinant) - 1) < 1e-6 else { return nil }
        self.init(rotation: rotation, translation: shift)
    }

    /// One coordinate as factors of x, y and z and a constant.
    private static func expression(_ text: Substring) -> (row: SIMD3<Double>, constant: Double)? {
        var row = SIMD3<Double>()
        var constant = 0.0
        // "-" starts a term, too, but belongs to it.
        let terms = text.replacingOccurrences(of: "-", with: "+-").split(separator: "+")
        guard !terms.isEmpty else { return nil }
        for term in terms {
            let sign = term.hasPrefix("-") ? -1.0 : 1.0
            let amount = term.drop { $0 == "-" }
            if let axis = ["x", "y", "z"].firstIndex(where: { amount.hasSuffix($0) }) {
                let factor = amount.dropLast().filter { $0 != "*" }
                guard let value = factor.isEmpty ? 1 : Double(factor) else { return nil }
                row[axis] += sign * value
            } else {
                let numbers = amount.split(separator: "/").compactMap { Double($0) }
                guard let numerator = numbers.first, numbers.count == amount.filter({ $0 == "/" }).count + 1,
                      numbers.count <= 2, numbers.dropFirst().first != 0 else { return nil }
                let value = numerator / (numbers.dropFirst().first ?? 1)
                // "0.3333" means a third: all translations are multiples of 1/24.
                let exact = (value * 24).rounded() / 24
                constant += sign * (abs(value - exact) < 0.002 ? exact : value)
            }
        }
        return (row, constant)
    }
}
