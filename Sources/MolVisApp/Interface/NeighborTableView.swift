import AppKit
import simd

/// Every neighbor of every atom, as found by the coordination analysis.
final class NeighborTableView: DataTableView {
    static let colSourceIndex = NSUserInterfaceItemIdentifier("srcIdx")
    static let colSourceElement = NSUserInterfaceItemIdentifier("srcElem")
    static let colTargetIndex = NSUserInterfaceItemIdentifier("tgtIdx")
    static let colTargetElement = NSUserInterfaceItemIdentifier("tgtElem")
    static let colDistance = NSUserInterfaceItemIdentifier("dist")
    static let colDX = NSUserInterfaceItemIdentifier("dx")
    static let colDY = NSUserInterfaceItemIdentifier("dy")
    static let colDZ = NSUserInterfaceItemIdentifier("dz")
    static let colImageX = NSUserInterfaceItemIdentifier("ix")
    static let colImageY = NSUserInterfaceItemIdentifier("iy")
    static let colImageZ = NSUserInterfaceItemIdentifier("iz")
    private static let displacementColumns = [colDX, colDY, colDZ]
    private static let imageColumns = [colImageX, colImageY, colImageZ]

    private var atoms: [Atom] = []
    private var neighbors: [CoordinationNeighbor] = []
    /// The atom that each neighbor belongs to.
    private var sources: [Int] = []
    private var filter = NeighborFilter("")

    override var recordCount: Int { neighbors.count }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // The closest pairs first, as those are the ones people look for.
        tableView.sortDescriptors = [NSSortDescriptor(key: Self.colDistance.rawValue, ascending: true)]
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    func update(analysis: CoordinationAnalysis, atoms: [Atom]) {
        self.atoms = atoms
        neighbors = analysis.neighbors
        // `offsets[i]..<offsets[i + 1]` are the neighbors of atom i.
        sources = zip(analysis.offsets, analysis.offsets.dropFirst()).enumerated().flatMap { atom, range in
            repeatElement(atom, count: max(0, range.1 - range.0))
        }
        reloadRecords()
    }

    override var columns: [DataColumn] {
        let displacement = zip(Self.displacementColumns, ["x", "y", "z"]).map { id, axis in
            DataColumn(id: id, title: "Δ\(axis) (Å)", width: 68, help: "From the atom to its neighbor along \(axis)")
        }
        let images = zip(Self.imageColumns, ["a", "b", "c"]).map { id, axis in
            DataColumn(id: id, title: "Cell \(axis)", width: 44,
                       help: "How many cells along \(axis) the neighbor lies away from the drawn atom")
        }
        return [
            DataColumn(id: Self.colSourceIndex, title: "Atom", width: 56),
            DataColumn(id: Self.colSourceElement, title: "Element", width: 60, isText: true),
            DataColumn(id: Self.colTargetIndex, title: "Neighbor", width: 64),
            DataColumn(id: Self.colTargetElement, title: "Element", width: 60, isText: true),
            DataColumn(id: Self.colDistance, title: "Distance (Å)", width: 100),
        ] + displacement + images
    }

    override func text(of record: Int, in column: NSUserInterfaceItemIdentifier) -> String? {
        switch column {
        case Self.colSourceIndex: return String(sources[record] + 1)
        case Self.colSourceElement: return atoms.element(at: sources[record])?.displayName
        case Self.colTargetIndex: return String(neighbors[record].atomIndex + 1)
        case Self.colTargetElement: return atoms.element(at: neighbors[record].atomIndex)?.displayName
        case Self.colDistance: return DecimalFormat.fixed(4).string(neighbors[record].distance)
        default:
            guard let value = sortValue(of: record, in: column) else { return nil }
            return DecimalFormat.fixed(Self.imageColumns.contains(column) ? 0 : 3).string(value)
        }
    }

    override func sortValue(of record: Int, in column: NSUserInterfaceItemIdentifier) -> Double? {
        let neighbor = neighbors[record]
        switch column {
        case Self.colSourceIndex: return Double(sources[record])
        case Self.colSourceElement: return atoms.element(at: sources[record]).map { Double($0.atomicNumber) }
        case Self.colTargetIndex: return Double(neighbor.atomIndex)
        case Self.colTargetElement: return atoms.element(at: neighbor.atomIndex).map { Double($0.atomicNumber) }
        case Self.colDistance: return Double(neighbor.distance)
        default:
            if let axis = Self.displacementColumns.firstIndex(of: column) { return Double(neighbor.displacement[axis]) }
            if let axis = Self.imageColumns.firstIndex(of: column) { return Double(neighbor.imageOffset[axis]) }
            return nil
        }
    }

    // MARK: Filter

    override var searchHint: String { "Atom number, element of the neighbor, d<2.5" }

    override var searchHelp: String {
        """
        Neighbors that match every term are shown. Terms are separated by spaces.
        12: neighbors of atom 12
        o: element or label of the neighbor contains the text
        d<2.5: distance in Å
        """
    }

    override func makeFilter() -> ((Int) -> Bool)? {
        filter = NeighborFilter(searchField.stringValue)
        guard !filter.isEmpty else { return nil }
        return { [filter, atoms, neighbors, sources] record in
            guard let target = atoms.element(at: neighbors[record].atomIndex) else { return false }
            return filter.matches(source: sources[record], target: target, distance: neighbors[record].distance)
        }
    }

    override var statusText: String {
        if let term = filter.unreadableTerm { return "The filter does not understand \u{201C}\(term)\u{201D}." }
        if neighbors.isEmpty { return "No neighbors within reach. Raise the reach in the Coordination section." }
        return rows.count == neighbors.count ? "\(rows.count) neighbors." : "\(rows.count) of \(neighbors.count) neighbors."
    }
}

/// The search text of the neighbor table. All of its terms must match, and one
/// that cannot be read matches nothing.
struct NeighborFilter {
    private(set) var unreadableTerm: String?
    /// Counted from 0, while the table and the search text count from 1.
    private var sourceIndex: Int?
    private var names: [String] = []
    private var distanceTests: [(Float) -> Bool] = []

    init(_ text: String) {
        for term in text.lowercased().split(whereSeparator: { $0.isWhitespace }) where unreadableTerm == nil {
            if !read(term) { unreadableTerm = String(term) }
        }
    }

    /// Take in one term. False when it makes no sense.
    private mutating func read(_ term: Substring) -> Bool {
        if term.first == "d", let second = term.dropFirst().first, "<>=".contains(second) {
            guard let test = TableFilter.comparison(term.dropFirst()) else { return false }
            distanceTests.append(test)
        } else if term.hasPrefix("src:") || term.allSatisfy({ $0.isNumber }) {
            guard let number = Int(term.hasPrefix("src:") ? term.dropFirst(4) : term) else { return false }
            sourceIndex = number - 1
        } else {
            names.append(String(term.hasPrefix("elem:") ? term.dropFirst(5) : term))
        }
        return true
    }

    var isEmpty: Bool { unreadableTerm == nil && sourceIndex == nil && names.isEmpty && distanceTests.isEmpty }

    func matches(source: Int, target: Atom, distance: Float) -> Bool {
        guard unreadableTerm == nil, sourceIndex == nil || sourceIndex == source else { return false }
        return distanceTests.allSatisfy { $0(distance) } && names.allSatisfy { target.symbolContains($0) }
    }
}
