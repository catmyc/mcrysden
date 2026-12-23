import simd

/// The search text of the atom table. Terms are separated by spaces and all of
/// them must match.
///
/// - `si`: element or label contains the text
/// - `cn:4`, `cn:>=4`: coordination number
/// - `x>0.5`, `b<=0.25`: Cartesian (x, y, z) or fractional (a, b, c) coordinate
/// - `box:0,0,0,5,5,5`: inside a box from one corner to the opposite one, in Å
/// - `sphere:0,0,0,3`: within a distance of a point, in Å
struct AtomFilter {
    /// What a term can look at.
    struct Subject {
        let atom: Atom
        let fractional: SIMD3<Float>?
        let coordination: Int?
    }

    typealias Test = (Subject) -> Bool

    /// The first term that makes no sense. Nothing matches then, because a list
    /// that ignores a mistyped limit would look like a correct answer.
    private(set) var unreadableTerm: String?
    private(set) var usesCoordination = false
    private var tests: [Test] = []

    init(_ text: String) {
        for term in text.split(whereSeparator: { $0.isWhitespace }) {
            let lowercased = term.lowercased()
            guard let test = Self.test(for: lowercased) else {
                unreadableTerm = String(term)
                return
            }
            usesCoordination = usesCoordination || lowercased.hasPrefix("cn:")
            tests.append(test)
        }
    }

    var isEmpty: Bool { tests.isEmpty && unreadableTerm == nil }

    func matches(_ subject: Subject) -> Bool {
        unreadableTerm == nil && tests.allSatisfy { $0(subject) }
    }

    private static func test(for term: String) -> Test? {
        if term.hasPrefix("cn:") { return coordination(term.dropFirst(3)) }
        if term.hasPrefix("box:") { return box(numbers(term.dropFirst(4))) }
        if term.hasPrefix("sphere:") { return sphere(numbers(term.dropFirst(7))) }
        if let axis = term.first, "xyzabc".contains(axis), let second = term.dropFirst().first, "<>=".contains(second) {
            return coordinate(axis, term.dropFirst())
        }
        return { $0.atom.symbolContains(term) }
    }

    private static func coordination(_ text: Substring) -> Test? {
        guard let compare = TableFilter.comparison(text) ?? TableFilter.comparison("=" + text) else { return nil }
        return { $0.coordination.map { compare(Float($0)) } ?? false }
    }

    private static func coordinate(_ axis: Character, _ comparison: Substring) -> Test? {
        guard let compare = TableFilter.comparison(comparison) else { return nil }
        if let index = Array("xyz").firstIndex(of: axis) { return { compare($0.atom.coord[index]) } }
        guard let index = Array("abc").firstIndex(of: axis) else { return nil }
        return { $0.fractional.map { compare($0[index]) } ?? false }
    }

    private static func box(_ limits: [Float]?) -> Test? {
        guard let limits, limits.count == 6 else { return nil }
        let low = SIMD3(limits[0], limits[1], limits[2]), high = SIMD3(limits[3], limits[4], limits[5])
        guard all(low .<= high) else { return nil }
        return { all($0.atom.coord .>= low) && all($0.atom.coord .<= high) }
    }

    private static func sphere(_ values: [Float]?) -> Test? {
        guard let values, values.count == 4, values[3] > 0 else { return nil }
        let center = SIMD3(Double(values[0]), Double(values[1]), Double(values[2]))
        let radius = Double(values[3])
        // Double, because the square of a large Float distance is infinite.
        return { simd_distance(SIMD3<Double>($0.atom.coord), center) <= radius }
    }

    /// Numbers separated by commas, or by semicolons to allow decimal commas.
    private static func numbers(_ text: Substring) -> [Float]? {
        let separator: Character = text.contains(";") ? ";" : ","
        let parts = text.split(separator: separator, omittingEmptySubsequences: false)
        let numbers = parts.compactMap { DecimalFormat.value(of: String($0)) }.map { Float($0) }
        return numbers.count == parts.count ? numbers : nil
    }
}

extension Atom {
    /// The label of the file, such as "Fe1". Some formats name atoms by their atomic
    /// number, which says less than the element symbol.
    var displayName: String {
        let isNumber = label.allSatisfy { $0.isNumber }   // also true without a label
        return isNumber ? ElementTable.symbol(atomicNumber) : label
    }

    func symbolContains(_ lowercasedText: String) -> Bool {
        ElementTable.symbol(atomicNumber).lowercased().contains(lowercasedText)
            || label.lowercased().contains(lowercasedText)
    }
}
