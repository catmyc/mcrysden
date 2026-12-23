import Foundation

/// The line under the viewport: what is going on, and what the user can do next.
struct StatusLine: Equatable {
    var symbol: String
    var text: String
    var hint = ""

    enum Plot { case bands, density, bandsAndDensity, bandSurface }

    /// The facts about a window that the line depends on.
    struct Situation {
        var openingFile: String?
        var isEmpty = false
        var isEditingKPath = false
        var plot: Plot?
        var mode = MeasurementMode.none
        var atomCount = 0
        var selectedCount = 0
        /// The first selected atoms in the order they were picked, such as "Si 1".
        var selectedNames: [String] = []
        /// The measured value with its unit.
        var result: String?
    }

    init(symbol: String, text: String, hint: String = "") {
        self.symbol = symbol
        self.text = text
        self.hint = hint
    }

    init(_ situation: Situation) {
        if let file = situation.openingFile {
            self.init(symbol: "hourglass", text: "Opening \(file)…")
        } else if situation.isEmpty {
            self.init(symbol: "doc", text: "No file open")
        } else if situation.isEditingKPath {
            self.init(symbol: "point.topleft.down.to.point.bottomright.curvepath",
                      text: "Editing the k-path: click a marked point to add it",
                      hint: "Arrow keys move between points, Return adds one, Esc leaves the point")
        } else if let plot = situation.plot {
            self.init(plot)
        } else if situation.mode != .none {
            self.init(measuring: situation)
        } else {
            self.init(selecting: situation)
        }
    }

    private init(_ plot: Plot) {
        let hint = "Move the pointer over the plot to read values"
        switch plot {
        case .bands: self.init(symbol: "chart.xyaxis.line", text: "Band structure", hint: hint)
        case .density: self.init(symbol: "chart.xyaxis.line", text: "Density of states", hint: hint)
        case .bandsAndDensity:
            self.init(symbol: "chart.xyaxis.line", text: "Band structure and density of states", hint: hint)
        case .bandSurface: self.init(symbol: "square.3.layers.3d", text: "Band surfaces", hint: "Drag to rotate")
        }
    }

    private init(measuring situation: Situation) {
        let mode = situation.mode
        let names = situation.selectedNames.joined(separator: " – ")
        if let result = situation.result {
            self.init(symbol: mode.symbolName, text: "\(mode.label) \(names): \(result)",
                      hint: "Esc starts a new measurement")
            return
        }
        let step = "click atom \(situation.selectedCount + 1) of \(mode.selectionCap)"
        self.init(symbol: mode.symbolName,
                  text: "\(mode.label)\(names.isEmpty ? "" : " " + names): \(step)",
                  hint: names.isEmpty ? "Esc ends measuring" : "Esc starts again")
    }

    private init(selecting situation: Situation) {
        let movement = "Drag to rotate, scroll to zoom, Option-drag to move"
        let names = situation.selectedNames
        switch situation.selectedCount {
        case 0 where situation.atomCount == 0:
            self.init(symbol: "cursorarrow", text: movement)
        case 0:
            self.init(symbol: "cursorarrow", text: "Click an atom to select it", hint: movement)
        case 1:
            self.init(symbol: "cursorarrow", text: "\(names.first ?? "1 atom") selected",
                      hint: "Click it again or press Esc to deselect it")
        case let count:
            let rest = count > names.count ? ", …" : ""
            self.init(symbol: "cursorarrow", text: "\(count) atoms selected: \(names.joined(separator: ", "))\(rest)",
                      hint: "Esc clears the selection")
        }
    }
}
