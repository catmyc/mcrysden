import AppKit
import simd

/// Result of an attempt to change a coordinate in the table.
enum EditCommitResult: Equatable {
    /// The controller changed the scene and updates the table itself.
    case accepted
    /// Nothing changed. The table shows the old value and the reason.
    case rejected(reason: String)
}

/// Every atom with its coordinates, which can be edited in place.
final class AtomTableView: DataTableView {
    static let colIndex = NSUserInterfaceItemIdentifier("index")
    static let colElement = NSUserInterfaceItemIdentifier("element")
    static let colCoordination = NSUserInterfaceItemIdentifier("coordination")
    static let colX = NSUserInterfaceItemIdentifier("x")
    static let colY = NSUserInterfaceItemIdentifier("y")
    static let colZ = NSUserInterfaceItemIdentifier("z")
    static let colA = NSUserInterfaceItemIdentifier("a")
    static let colB = NSUserInterfaceItemIdentifier("b")
    static let colC = NSUserInterfaceItemIdentifier("c")
    private static let cartesianColumns = [colX, colY, colZ]
    private static let fractionalColumns = [colA, colB, colC]

    /// Called with the indices of all selected atoms, including those that the
    /// filter hides.
    var onSelectionChange: (([Int]) -> Void)?
    /// Called with the displayed row, the column and the new number as text.
    var onCommitEdit: ((Int, NSUserInterfaceItemIdentifier, String) -> EditCommitResult)?
    /// False while the shown atoms are not the ones of the file, such as in a supercell.
    var isEditingEnabled = true { didSet { updateStatus() } }
    var editingDisabledReason: String? { didSet { updateStatus() } }
    /// Why the last edit was refused, until the next one succeeds.
    private(set) var lastRejectionReason: String? { didSet { updateStatus() } }

    private var atoms: [Atom] = []
    /// Fractional coordinates of all atoms, or empty without a usable cell.
    private var fractional: [SIMD3<Float>] = []
    private var coordinationNumbers: [Int]?
    private var filter = AtomFilter("")
    private var selectedAtoms: [Int] = []
    /// The displayed row of each atom, or -1 while the filter hides it.
    private var rowOfAtom: [Int] = []

    /// The atom in each displayed row.
    var filteredAtomIndices: [Int] { rows }

    // MARK: Data

    /// Show these atoms. Keeps the search text and the sort order.
    func update(atoms: [Atom], cell: Cell?, selectedAtoms: [Int], coordinationNumbers: [Int]? = nil) {
        self.atoms = atoms
        fractional = Self.fractionalCoordinates(of: atoms, in: cell)
        self.coordinationNumbers = coordinationNumbers?.count == atoms.count ? coordinationNumbers : nil
        self.selectedAtoms = validSelection(selectedAtoms)
        lastRejectionReason = nil
        updateColumnVisibility()
        reloadRecords()
    }

    func updateCoordinationNumbers(_ numbers: [Int]?) {
        let usable = numbers?.count == atoms.count ? numbers : nil
        guard usable != coordinationNumbers else { return }
        coordinationNumbers = usable
        updateColumnVisibility()
        reloadRecords()
    }

    /// Select atoms without calling `onSelectionChange`.
    func setSelectedAtomIndices(_ indices: [Int]) {
        selectedAtoms = validSelection(indices)
        showSelection()
    }

    private func validSelection(_ indices: [Int]) -> [Int] {
        Set(indices.filter { atoms.indices.contains($0) }).sorted()
    }

    /// The matrix is inverted once, not once per atom.
    private static func fractionalCoordinates(of atoms: [Atom], in cell: Cell?) -> [SIMD3<Float>] {
        guard let cell else { return [] }
        let a = SIMD3<Double>(cell.a), b = SIMD3<Double>(cell.b), c = SIMD3<Double>(cell.c)
        let matrix = simd_double3x3(a, b, c)
        let edges = simd_length(a) * simd_length(b) * simd_length(c)
        // Vectors in one plane have no volume, and nothing can be expressed in them.
        guard edges.isFinite, edges > 0, abs(matrix.determinant) / edges > 1e-12 else { return [] }
        let inverse = matrix.inverse
        return atoms.map { SIMD3<Float>(inverse * SIMD3<Double>($0.coord)) }
    }

    private func updateColumnVisibility() {
        for column in tableView.tableColumns {
            if Self.fractionalColumns.contains(column.identifier) { column.isHidden = fractional.isEmpty }
            if column.identifier == Self.colCoordination { column.isHidden = coordinationNumbers == nil }
        }
    }

    // MARK: Columns

    override var recordCount: Int { atoms.count }

    override var columns: [DataColumn] {
        let cartesian = zip(Self.cartesianColumns, ["x", "y", "z"]).map { id, axis in
            DataColumn(id: id, title: "\(axis) (Å)", width: 70, help: "Cartesian \(axis) coordinate", isEditable: true)
        }
        let fractional = zip(Self.fractionalColumns, ["a", "b", "c"]).map { id, axis in
            DataColumn(id: id, title: axis, width: 68, help: "Fractional coordinate along cell vector \(axis)", isEditable: true)
        }
        return [
            DataColumn(id: Self.colIndex, title: "Atom", width: 56),
            DataColumn(id: Self.colElement, title: "Element", width: 60, isText: true),
            DataColumn(id: Self.colCoordination, title: "Neighbors", width: 66, help: "Coordination number"),
        ] + cartesian + fractional
    }

    override func text(of atom: Int, in column: NSUserInterfaceItemIdentifier) -> String? {
        guard atoms.indices.contains(atom) else { return nil }
        switch column {
        case Self.colIndex: return String(atom + 1)
        case Self.colElement: return atoms[atom].displayName
        case Self.colCoordination: return coordinationNumbers.map { String($0[atom]) }
        default:
            guard let number = coordinate(of: atom, in: column), number.isFinite else { return nil }
            let decimals = Self.fractionalColumns.contains(column) ? 5 : 4
            return DecimalFormat.fixed(decimals).string(number)
        }
    }

    override func sortValue(of atom: Int, in column: NSUserInterfaceItemIdentifier) -> Double? {
        switch column {
        case Self.colIndex: return Double(atom)
        case Self.colElement: return Double(atoms[atom].atomicNumber)
        case Self.colCoordination: return coordinationNumbers.map { Double($0[atom]) }
        default:
            guard let number = coordinate(of: atom, in: column), number.isFinite else { return nil }
            return Double(number)
        }
    }

    private func coordinate(of atom: Int, in column: NSUserInterfaceItemIdentifier) -> Float? {
        if let axis = Self.cartesianColumns.firstIndex(of: column) { return atoms[atom].coord[axis] }
        if let axis = Self.fractionalColumns.firstIndex(of: column) { return fractional.element(at: atom)?[axis] }
        return nil
    }

    // MARK: Filter

    override var searchHint: String { "Element, label, cn:4, x>0.5, a<=0.25" }

    override var searchHelp: String {
        """
        Atoms that match every term are shown. Terms are separated by spaces.
        si: element or label contains the text
        cn:4 or cn:>=4: coordination number
        x>0.5: Cartesian coordinate x, y or z in Å
        a<=0.25: fractional coordinate a, b or c
        box:0,0,0,5,5,5: between two opposite corners, in Å
        sphere:0,0,0,3: within 3 Å of a point
        """
    }

    override func makeFilter() -> ((Int) -> Bool)? {
        filter = AtomFilter(searchField.stringValue)
        guard !filter.isEmpty else { return nil }
        return { [filter, atoms, fractional, coordinationNumbers] index in
            filter.matches(AtomFilter.Subject(atom: atoms[index], fractional: fractional.element(at: index),
                                              coordination: coordinationNumbers?[index]))
        }
    }

    override var statusText: String {
        if let lastRejectionReason, !lastRejectionReason.isEmpty { return lastRejectionReason }
        if let term = filter.unreadableTerm { return "The filter does not understand \u{201C}\(term)\u{201D}." }
        let count = rows.count == atoms.count ? "\(atoms.count) atoms." : "\(rows.count) of \(atoms.count) atoms."
        if isEditingEnabled { return "\(count) Double-click a coordinate to change it." }
        return "\(count) \(editingDisabledReason ?? "")"
    }

    // MARK: Selection

    override func rowsDidChange() {
        rowOfAtom = Array(repeating: -1, count: atoms.count)
        for (row, atom) in rows.enumerated() { rowOfAtom[atom] = row }
        showSelection()
    }

    private func showSelection() {
        let selectedRows = IndexSet(selectedAtoms.map { rowOfAtom[$0] }.filter { $0 >= 0 })
        select(selectedRows)
        if let first = selectedRows.first { tableView.scrollRowToVisible(first) }
    }

    override func selectionDidChange() {
        let hidden = selectedAtoms.filter { rowOfAtom[$0] < 0 }
        let visible = tableView.selectedRowIndexes.compactMap { rows.element(at: $0) }
        let selection = (hidden + visible).sorted()
        guard selection != selectedAtoms else { return }
        selectedAtoms = selection
        onSelectionChange?(selection)
    }

    // MARK: Editing

    override func tableView(_ tableView: NSTableView, shouldEdit tableColumn: NSTableColumn?, row: Int) -> Bool {
        isEditingEnabled && super.tableView(tableView, shouldEdit: tableColumn, row: row)
    }

    override func commitEdit(_ text: String, row: Int, column: NSUserInterfaceItemIdentifier) {
        guard let number = DecimalFormat.value(of: text) else {
            return reject("\u{201C}\(text)\u{201D} is not a number.")
        }
        switch onCommitEdit?(row, column, String(number)) ?? .rejected(reason: "") {
        case .accepted: lastRejectionReason = nil
        case .rejected(let reason): reject(reason)
        }
    }

    /// Bring the old value back and say why.
    private func reject(_ reason: String) {
        NSSound.beep()
        tableView.reloadData()
        lastRejectionReason = reason
        tableView.setAccessibilityHelp(reason)
    }
}
