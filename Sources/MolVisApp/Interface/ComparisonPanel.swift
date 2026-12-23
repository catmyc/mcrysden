import Foundation
import simd
import AppKit

/// How far the atoms moved between two structures, in total and per element.
final class ComparisonPanelView: NSView, NSTableViewDataSource, NSTableViewDelegate {

    let titleField: NSTextField
    let summaryField: NSTextField
    let tableView: NSTableView
    /// Asks the controller to open another file to compare with.
    var onChooseReference: (() -> Void)?

    private let scrollView: NSScrollView
    private var perElement: [StructureComparisonElementResult] = []

    static let colElement = NSUserInterfaceItemIdentifier("element")
    static let colMatched = NSUserInterfaceItemIdentifier("matched")
    static let colRMS = NSUserInterfaceItemIdentifier("rms")

    override init(frame frameRect: NSRect) {
        titleField = NSTextField(labelWithString: "")
        summaryField = NSTextField(labelWithString: "")
        scrollView = NSScrollView()
        tableView = NSTableView()
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        titleField = NSTextField(labelWithString: "")
        summaryField = NSTextField(labelWithString: "")
        scrollView = NSScrollView()
        tableView = NSTableView()
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        titleField.translatesAutoresizingMaskIntoConstraints = false
        summaryField.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        summaryField.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        summaryField.textColor = .secondaryLabelColor
        summaryField.maximumNumberOfLines = 0
        summaryField.lineBreakMode = .byWordWrapping

        let chooseButton = NSButton(title: "Compare with another file…", target: self,
                                    action: #selector(chooseReference(_:)))
        chooseButton.translatesAutoresizingMaskIntoConstraints = false
        chooseButton.bezelStyle = .rounded

        addSubview(titleField)
        addSubview(summaryField)
        addSubview(scrollView)
        addSubview(chooseButton)

        NSLayoutConstraint.activate([
            titleField.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            titleField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            summaryField.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 6),
            summaryField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            summaryField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            scrollView.topAnchor.constraint(equalTo: summaryField.bottomAnchor, constant: 8),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: chooseButton.topAnchor, constant: -8),
            chooseButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            chooseButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])

        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder

        tableView.addColumn(DataColumn(id: Self.colElement, title: "Element", width: 90, isText: true))
        tableView.addColumn(DataColumn(id: Self.colMatched, title: "Matched atoms", width: 100))
        tableView.addColumn(DataColumn(id: Self.colRMS, title: "RMS displacement (Å)", width: 150))
        // A handful of rows in alphabetical order needs no sorting.
        tableView.tableColumns.forEach { $0.sortDescriptorPrototype = nil }
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = false
        tableView.dataSource = self
        tableView.delegate = self
        scrollView.documentView = tableView
    }

    @objc private func chooseReference(_ sender: Any?) {
        onChooseReference?()
    }

    /// Update the panel with a fresh comparison result.
    func update(referenceTitle: String, result: StructureComparisonResult) {
        titleField.stringValue = "Comparison with \(referenceTitle)"
        perElement = result.perElement
        tableView.reloadData()

        summaryField.stringValue = Self.summary(of: result)
    }

    private static func summary(of result: StructureComparisonResult) -> String {
        guard result.isComplete else { return "The structures are too large to compare." }
        let limit = DecimalFormat.fixed(2).string(result.maxMatchDistance)
        guard let rms = result.rmsDisplacement, let mean = result.meanDisplacement, let max = result.maxDisplacement else {
            return "No atom has a partner of the same element within \(limit) Å."
        }
        let format = DecimalFormat.fixed(4)
        return """
            Displacement: RMS \(format.string(rms)) Å, mean \(format.string(mean)) Å, largest \(format.string(max)) Å
            Matched atoms: \(result.matchedPairCount), each at most \(limit) Å from its partner
            Without a partner: \(result.unmatchedSourceIndices.count) here, \(result.unmatchedTargetIndices.count) in the other file
            """
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        perElement.count
    }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard let id = tableColumn?.identifier,
              row >= 0, row < perElement.count else { return nil }
        let entry = perElement[row]
        switch id {
        case Self.colElement:
            return ElementTable.symbol(entry.atomicNumber)
        case Self.colMatched:
            return "\(entry.matchedCount)"
        case Self.colRMS:
            return entry.rmsDisplacement.map { DecimalFormat.fixed(4).string($0) } ?? "\u{2014}"
        default:
            return nil
        }
    }
}
