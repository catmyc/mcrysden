import Foundation
import simd

/// The selected atoms, their neighbours and the measurement, ready to show and to copy.
struct SelectionReadout: Equatable {
    struct AtomRow: Equatable, Identifiable {
        /// The number shown to the user, counted from 1.
        let id: Int
        let atomicNumber: Int
        let position: SIMD3<Float>
        let fractional: SIMD3<Float>?

        var symbol: String { ElementTable.symbol(atomicNumber) }
        var name: String { "\(symbol) \(id)" }
    }

    struct Neighbour: Equatable {
        let name: String
        let distance: Float
        /// Which copy of the cell the neighbour is in, such as "1 0 −1"; empty for the shown cell.
        let image: String
    }

    struct Coordination: Equatable, Identifiable {
        let id: Int
        let name: String
        let number: Int
        let neighbours: [Neighbour]
        /// How many neighbours the list leaves out.
        let omitted: Int
    }

    struct Measurement: Equatable {
        let mode: MeasurementMode
        let value: String
        let names: [String]
    }

    private(set) var measurement: Measurement?
    private(set) var atoms: [AtomRow] = []
    private(set) var selectedCount = 0
    private(set) var coordination: [Coordination] = []

    var omittedAtoms: Int { selectedCount - atoms.count }

    /// nil when nothing is selected. The readout is built again for every redraw, so it holds the
    /// first `atomLimit` atoms only.
    init?(_ scene: Scene, analysis: CoordinationAnalysis?, coordinationNumbers: [Int], atomLimit: Int = 200) {
        // A stale index can be out of range for a moment while a new structure is installed.
        let selection = scene.selectedAtoms.filter(scene.atoms.indices.contains)
        guard !selection.isEmpty else { return nil }
        selectedCount = selection.count
        atoms = selection.prefix(atomLimit).map { index in
            let atom = scene.atoms[index]
            return AtomRow(id: index + 1, atomicNumber: atom.atomicNumber, position: atom.coord,
                           fractional: scene.cell == nil ? nil : scene.fractionalCoord(atom.coord))
        }
        measurement = scene.measurementResult.map { Measurement($0, atoms: scene.atoms) }
        if let analysis, coordinationNumbers.count == scene.atoms.count {
            coordination = selection.prefix(8).map { index in
                Coordination(index, number: coordinationNumbers[index], analysis: analysis, atoms: scene.atoms)
            }
        }
    }

    // MARK: - Text

    /// Columns are separated by tabs, so that the text can be pasted into a spreadsheet.
    var text: String {
        var blocks: [String] = []
        if let measurement {
            let names = measurement.names.joined(separator: " – ")
            blocks.append("\(measurement.mode.label) \(names): \(measurement.value)")
        }
        blocks.append(atomTable)
        blocks += coordination.map(Self.neighbourTable)
        return blocks.joined(separator: "\n\n")
    }

    private var atomTable: String {
        let hasFractional = atoms.contains { $0.fractional != nil }
        var header = ["Atom", "Element", "x (Å)", "y (Å)", "z (Å)"]
        if hasFractional { header += ["a", "b", "c"] }
        var lines = [header.joined(separator: "\t")]
        lines += atoms.map { atom in
            var cells = ["\(atom.id)", atom.symbol] + Self.numbers(atom.position)
            if let fractional = atom.fractional { cells += Self.numbers(fractional) }
            return cells.joined(separator: "\t")
        }
        if omittedAtoms > 0 { lines.append("… and \(omittedAtoms) more atoms") }
        return lines.joined(separator: "\n")
    }

    private static func neighbourTable(_ entry: Coordination) -> String {
        var lines = ["\(entry.name): coordination number \(entry.number)", "Neighbour\tDistance (Å)\tCell"]
        lines += entry.neighbours.map { "\($0.name)\t\(number($0.distance))\t\($0.image)" }
        if entry.omitted > 0 { lines.append("… and \(entry.omitted) more neighbours") }
        return lines.joined(separator: "\n")
    }

    static func numbers(_ vector: SIMD3<Float>) -> [String] { (0..<3).map { number(vector[$0]) } }

    /// `String(format:)` without a locale always writes a decimal point.
    static func number(_ value: Float) -> String { String(format: "%.3f", value) }
}

extension SelectionReadout.Measurement {
    init(_ result: MeasurementResult, atoms: [Atom]) {
        mode = result.mode
        value = result.mode == .distance
            ? String(format: "%.3f Å", result.value)
            : String(format: "%.1f°", result.value)
        names = result.atomIndices.filter(atoms.indices.contains).map { index in
            "\(ElementTable.symbol(atoms[index].atomicNumber)) \(index + 1)"
        }
    }
}

private extension SelectionReadout.Coordination {
    init(_ index: Int, number: Int, analysis: CoordinationAnalysis, atoms: [Atom]) {
        let limit = 16
        let valid = analysis.neighbors(of: index)
            .filter { atoms.indices.contains($0.atomIndex) && $0.distance.isFinite }
        // Equal distances are ordered by atom and cell, so that the list does not jump.
        let sorted = valid.sorted { lhs, rhs in
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            if lhs.atomIndex != rhs.atomIndex { return lhs.atomIndex < rhs.atomIndex }
            return Self.cells(lhs).lexicographicallyPrecedes(Self.cells(rhs))
        }
        id = index + 1
        name = "\(ElementTable.symbol(atoms[index].atomicNumber)) \(index + 1)"
        self.number = number
        omitted = max(0, sorted.count - limit)
        neighbours = sorted.prefix(limit).map { neighbour in
            let symbol = ElementTable.symbol(atoms[neighbour.atomIndex].atomicNumber)
            let cells = Self.cells(neighbour)
            let image = cells.allSatisfy { $0 == 0 } ? "" : cells.map { "\($0)" }.joined(separator: " ")
            return SelectionReadout.Neighbour(name: "\(symbol) \(neighbour.atomIndex + 1)",
                                              distance: neighbour.distance, image: image)
        }
    }

    static func cells(_ neighbour: CoordinationNeighbor) -> [Int] {
        [Int(neighbour.imageOffset.x), Int(neighbour.imageOffset.y), Int(neighbour.imageOffset.z)]
    }
}
