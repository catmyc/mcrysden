import Foundation
import simd

import MolEnvSpglib

/// A symmetry operation in fractions of the cell.
struct SymmetryOperation {
    var rotation: simd_double3x3
    var translation: SIMD3<Double>

    static let identity = SymmetryOperation(rotation: matrix_identity_double3x3, translation: .zero)

    func callAsFunction(_ position: SIMD3<Double>) -> SIMD3<Double> {
        rotation * position + translation
    }

    /// How much the operation changes the lengths and angles of a cell: the largest change of a
    /// product of two cell vectors, relative to their lengths. 0 for a symmetry of the lattice.
    func mismatch(with cell: Cell) -> Double {
        let basis = simd_double3x3(SIMD3(cell.a), SIMD3(cell.b), SIMD3(cell.c))
        let images = basis * rotation
        var largest = 0.0
        for i in 0..<3 {
            for j in i..<3 {
                let change = abs(simd_dot(images[i], images[j]) - simd_dot(basis[i], basis[j]))
                largest = max(largest, change / (simd_length(basis[i]) * simd_length(basis[j])))
            }
        }
        return largest
    }
}

/// A choice of axes and origin for a space group, from the table of 530 settings in spglib,
/// or for a layer group.
struct SpaceGroupSetting {
    /// Position in the table; negative for layer groups.
    let hallNumber: Int
    /// 1 to 230 in the International Tables, 1 to 80 for a layer group.
    let number: Int
    let hallSymbol: String
    /// "1" or "2" for the origin, "H" or "R" for the axes of a rhombohedral lattice, "b1" and the
    /// like for monoclinic cells, "cab" and the like for permuted axes. Empty for the standard.
    let choice: String
    /// The letter of the lattice: P, A, B, C, I, F or R.
    let centring: String
    /// The Hermann-Mauguin symbols without blanks and in small letters.
    let symbols: Set<String>

    static let all = (1...530).compactMap(SpaceGroupSetting.init(hallNumber:))
    static let layers = (1...116).compactMap { SpaceGroupSetting(hallNumber: -$0) }

    init?(hallNumber: Int) {
        var entry = MolEnvSpglibSetting()
        guard molenv_spglib_setting(Int32(hallNumber), &entry) != 0 else { return nil }
        self.hallNumber = hallNumber
        number = Int(entry.number)
        hallSymbol = Self.text(entry.hall_symbol).lowercased()
        choice = Self.text(entry.choice)

        let full = Self.text(entry.full_symbol)
        centring = full.prefix(1).uppercased()
        var names = Self.text(entry.symbols).components(separatedBy: " = ")
        if hallNumber > 0, (3...15).contains(number) {
            // The first name is that of the group, which all its settings share. "P 1 21/n 1" is
            // usually written "P 21/n".
            names.removeFirst()
            names.append(full.split(separator: " ").filter { $0 != "1" }.joined())
        }
        symbols = Set((names + [full]).map(Self.normalized))
    }

    var operations: [SymmetryOperation] {
        var rotations = [Int32](repeating: 0, count: 192 * 9)
        var translations = [Double](repeating: 0, count: 192 * 3)
        let count = Int(molenv_spglib_setting_operations(Int32(hallNumber), &rotations, &translations))
        return (0..<count).map { index in
            let rows = (0..<3).map { row -> SIMD3<Double> in
                let first = index * 9 + row * 3
                return SIMD3(Double(rotations[first]), Double(rotations[first + 1]), Double(rotations[first + 2]))
            }
            let shift = SIMD3(translations[index * 3], translations[index * 3 + 1], translations[index * 3 + 2])
            return SymmetryOperation(rotation: simd_double3x3(rows: rows), translation: shift)
        }
    }

    // MARK: Search

    /// The settings with a Hermann-Mauguin symbol in any usual spelling: "F m -3 m", "Fm3m",
    /// "P 21/n", "P 1 21/n 1", "P 63/m m c", "C m c a".
    static func named(_ symbol: String) -> [SpaceGroupSetting] {
        let name = normalized(symbol)
        let exact = all.filter { $0.symbols.contains(name) }
        if !exact.isEmpty { return exact }
        // Before 1992 the letter e, for a glide plane along two axes, was written as one of them.
        let older = all.filter { $0.symbols.contains { isOlderForm(name, of: $0) } }
        if !older.isEmpty { return older }
        // Cubic symbols are often written without the minus sign.
        return all.filter { setting in
            setting.number >= 195 && setting.symbols.contains { $0.filter { $0 != "-" } == name }
        }
    }

    private static func isOlderForm(_ name: String, of symbol: String) -> Bool {
        guard symbol.contains("e"), name.count == symbol.count else { return false }
        return zip(name, symbol).allSatisfy { $0 == $1 || ($1 == "e" && "abc".contains($0)) }
    }

    private static func normalized(_ symbol: String) -> String {
        symbol.lowercased().filter { !$0.isWhitespace && $0 != "_" }
    }

    /// Reads a character array of a C structure.
    private static func text<T>(_ characters: T) -> String {
        withUnsafeBytes(of: characters) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
