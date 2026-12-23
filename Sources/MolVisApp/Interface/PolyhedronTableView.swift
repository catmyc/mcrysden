import AppKit

/// Shape of the coordination polyhedron around each atom.
final class PolyhedronTableView: DataTableView {
    static let colIndex = NSUserInterfaceItemIdentifier("index")
    static let colElement = NSUserInterfaceItemIdentifier("element")
    static let colCoordination = NSUserInterfaceItemIdentifier("cn")
    static let colVolume = NSUserInterfaceItemIdentifier("volume")
    static let colDistortion = NSUserInterfaceItemIdentifier("distortion")
    static let colAngle = NSUserInterfaceItemIdentifier("angle")
    static let colRatio = NSUserInterfaceItemIdentifier("ratio")

    private var atoms: [Atom] = []
    private var metrics: [PolyhedronMetrics] = []

    /// Show one entry per atom. Metrics that do not belong to these atoms clear the table.
    func update(atoms: [Atom], metrics: [PolyhedronMetrics]?) {
        self.atoms = atoms
        self.metrics = metrics.flatMap { $0.count == atoms.count ? $0 : nil } ?? []
        reloadRecords()
    }

    override var recordCount: Int { metrics.count }

    override var columns: [DataColumn] {
        [
            DataColumn(id: Self.colIndex, title: "Atom", width: 56),
            DataColumn(id: Self.colElement, title: "Element", width: 64, isText: true),
            DataColumn(id: Self.colCoordination, title: "Neighbors", width: 72, help: "Coordination number"),
            DataColumn(id: Self.colVolume, title: "Volume (Å³)", width: 90, help: "Volume between the neighbors"),
            DataColumn(id: Self.colRatio, title: "Volume / ideal", width: 98,
                       help: "Volume divided by that of the regular polyhedron with the same average bond length"),
            DataColumn(id: Self.colDistortion, title: "Bond variation (%)", width: 118,
                       help: "Average difference between a bond length and the mean bond length"),
            DataColumn(id: Self.colAngle, title: "Angle deviation (°)", width: 122,
                       help: "Root-mean-square difference from the angles of the regular polyhedron, or from the mean angle when there is none"),
        ]
    }

    override func text(of atom: Int, in column: NSUserInterfaceItemIdentifier) -> String? {
        switch column {
        case Self.colIndex: return String(atom + 1)
        case Self.colElement: return atoms[atom].displayName
        case Self.colCoordination: return String(metrics[atom].neighborCount)
        default:
            let decimals = column == Self.colVolume || column == Self.colRatio ? 3 : 2
            return sortValue(of: atom, in: column).map { DecimalFormat.fixed(decimals).string($0) } ?? "\u{2014}"
        }
    }

    override func sortValue(of atom: Int, in column: NSUserInterfaceItemIdentifier) -> Double? {
        let metric = metrics[atom]
        switch column {
        case Self.colIndex: return Double(atom)
        case Self.colElement: return Double(atoms[atom].atomicNumber)
        case Self.colCoordination: return Double(metric.neighborCount)
        case Self.colVolume: return metric.volume.map { Double($0) }
        case Self.colRatio: return metric.volumeRatio.map { Double($0) }
        case Self.colDistortion: return metric.bondLengthDistortion.map { Double($0) * 100 }
        case Self.colAngle: return metric.angleDeviation.map { Double($0) }
        default: return nil
        }
    }

    override var searchHint: String { "Element or label" }

    override func makeFilter() -> ((Int) -> Bool)? {
        let terms = searchField.stringValue.lowercased().split(whereSeparator: { $0.isWhitespace }).map { String($0) }
        guard !terms.isEmpty else { return nil }
        return { [atoms] atom in terms.allSatisfy { atoms[atom].symbolContains($0) } }
    }

    override var statusText: String {
        if metrics.isEmpty { return "No polyhedra. Turn on the neighbor search in the Coordination section." }
        return rows.count == metrics.count ? "\(rows.count) atoms." : "\(rows.count) of \(metrics.count) atoms."
    }
}
