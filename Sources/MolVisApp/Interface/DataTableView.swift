import AppKit

/// A column of a `DataTableView`.
struct DataColumn {
    let id: NSUserInterfaceItemIdentifier
    let title: String
    let width: CGFloat
    /// Explains a short title when the pointer rests on the header.
    var help = ""
    var isText = false
    var isEditable = false
}

/// A search field above a table, with a status line below it. The atom, neighbor
/// and polyhedron tables each fill it with their own records.
///
/// Cells are text that is made when a row is drawn, so the number of records
/// matters only for sorting and filtering. `rows` holds the result of both.
class DataTableView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let searchField = NSSearchField()
    let tableView = NSTableView()
    let statusField = NSTextField(wrappingLabelWithString: "")
    /// The record behind each displayed row.
    private(set) var rows: [Int] = []
    /// All records in the chosen order. It is kept, because sorting takes longer
    /// than filtering and typing in the search field does not change it.
    private var sortedRecords: [Int] = []
    /// True while the table itself changes the selection, which is not reported.
    private var isUpdating = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    // MARK: What a subclass provides

    var columns: [DataColumn] { [] }
    /// Shown in the empty search field, and in full when the pointer rests on it.
    var searchHint: String { "" }
    var searchHelp: String { "" }
    var recordCount: Int { 0 }
    /// Reads the search text. The result tells which records match; nil means all.
    func makeFilter() -> ((Int) -> Bool)? { nil }
    func text(of record: Int, in column: NSUserInterfaceItemIdentifier) -> String? { nil }
    /// The number to sort by, or nil for a record without one, which goes last.
    func sortValue(of record: Int, in column: NSUserInterfaceItemIdentifier) -> Double? { nil }
    var statusText: String { "" }
    /// Called after `rows` changed and the table reloaded.
    func rowsDidChange() {}
    /// Called when the user selects other rows.
    func selectionDidChange() {}
    /// Called with what was typed into an editable cell.
    func commitEdit(_ text: String, row: Int, column: NSUserInterfaceItemIdentifier) {}

    // MARK: Rows

    /// The records changed: sort and filter them again.
    func reloadRecords() {
        sortedRecords = sortRecords()
        filterRows()
    }

    private func filterRows() {
        rows = makeFilter().map { matches in sortedRecords.filter(matches) } ?? sortedRecords
        isUpdating = true
        tableView.reloadData()
        isUpdating = false
        rowsDidChange()
        updateStatus()
    }

    func updateStatus() { statusField.stringValue = statusText }

    /// Select rows without reporting it as the user's choice.
    func select(_ rows: IndexSet) {
        isUpdating = true
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
        isUpdating = false
    }

    private func sortRecords() -> [Int] {
        guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key else {
            return Array(0..<recordCount)
        }
        let column = NSUserInterfaceItemIdentifier(key)
        let ascending = descriptor.ascending
        let last: Double = ascending ? .infinity : -.infinity
        // Each value is read once, because a sort compares it many times.
        var keyed = (0..<recordCount).map { (record: $0, value: sortValue(of: $0, in: column) ?? last) }
        keyed.sort { a, b in
            if a.value == b.value { return a.record < b.record }
            return ascending ? a.value < b.value : a.value > b.value
        }
        return keyed.map { $0.record }
    }

    /// The text in a displayed row, or nil when the row or the value does not exist.
    func value(atRow row: Int, columnIdentifier: NSUserInterfaceItemIdentifier) -> String? {
        rows.element(at: row).flatMap { text(of: $0, in: columnIdentifier) }
    }

    // MARK: Table and search field

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        tableColumn.flatMap { value(atRow: row, columnIdentifier: $0.identifier) }
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        reloadRecords()
    }

    func tableView(_ tableView: NSTableView, shouldEdit tableColumn: NSTableColumn?, row: Int) -> Bool {
        tableColumn?.isEditable ?? false
    }

    func tableView(_ tableView: NSTableView, setObjectValue object: Any?, for tableColumn: NSTableColumn?, row: Int) {
        guard let column = tableColumn?.identifier, let text = object as? String,
              // Leaving a cell as it is must not round the stored number to the shown digits.
              text != value(atRow: row, columnIdentifier: column) else { return }
        commitEdit(text, row: row, column: column)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !isUpdating { selectionDidChange() }
    }

    @objc func searchChanged(_ sender: NSSearchField) { filterRows() }

    private func setUp() {
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.placeholderString = searchHint
        searchField.toolTip = searchHelp
        statusField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusField.textColor = .secondaryLabelColor

        columns.forEach(tableView.addColumn)
        tableView.intercellSpacing = NSSize(width: 10, height: 2)
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.allowsMultipleSelection = true
        tableView.dataSource = self
        tableView.delegate = self

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = tableView

        for view in [searchField, scrollView, statusField] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let margin: CGFloat = 10
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: topAnchor, constant: margin),
            searchField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin),
            searchField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -margin),
            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: margin),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: statusField.topAnchor, constant: -6),
            statusField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin),
            statusField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -margin),
            statusField.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }
}

extension NSTableView {
    /// Numbers are right-aligned with digits of equal width, so that they compare
    /// at a glance. Every column sorts when its header is clicked.
    func addColumn(_ column: DataColumn) {
        let tableColumn = NSTableColumn(identifier: column.id)
        tableColumn.title = column.title
        tableColumn.width = column.width
        tableColumn.minWidth = min(column.width, 44)
        tableColumn.isEditable = column.isEditable
        tableColumn.headerToolTip = column.help
        tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.id.rawValue, ascending: true)
        if !column.isText, let cell = tableColumn.dataCell as? NSTextFieldCell {
            cell.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            cell.alignment = .right
            tableColumn.headerCell.alignment = .right
        }
        addTableColumn(tableColumn)
    }
}

/// Terms such as `>=0.5` in the search field of a table.
enum TableFilter {
    /// The test that `text` describes, or nil when it is not a comparison.
    static func comparison(_ text: some StringProtocol) -> ((Float) -> Bool)? {
        let operators: [(String, (Float, Float) -> Bool)] = [
            (">=", { $0 >= $1 }), ("<=", { $0 <= $1 }), ("==", isEqual),
            (">", { $0 > $1 }), ("<", { $0 < $1 }), ("=", isEqual),
        ]
        guard let (symbol, compare) = operators.first(where: { text.hasPrefix($0.0) }),
              let limit = DecimalFormat.value(of: String(text.dropFirst(symbol.count))).map({ Float($0) }) else { return nil }
        return { compare($0, limit) }
    }

    /// Equal as far as the table shows it.
    private static func isEqual(_ a: Float, _ b: Float) -> Bool { abs(a - b) <= 1e-3 }
}
