import AppKit

/// A density of states prepared for drawing.
struct DOSPlot {
    struct Curve {
        /// The name in the legend. Both spins of a state share it, and the colour.
        let name: String
        let isTotal: Bool
        /// Spin down has negative values, so that it appears on the other side of zero.
        let values: [Float]
    }

    let energies: [Float]
    let curves: [Curve]
    let energyRange: ClosedRange<Double>
    let unit: String
    let hasSpinDown: Bool
    /// Position of each name in the palette. The total has none unless it stands alone.
    private let paletteIndices: [String: Int]

    /// Nil without two samples of increasing energy.
    init?(_ dos: DensityOfStates) {
        let energies = dos.energies
        guard energies.count > 1, energies.allSatisfy(\.isFinite),
              zip(energies, energies.dropFirst()).allSatisfy({ $0 < $1 }) else { return nil }
        let series = dos.series.filter { $0.values.count == energies.count && $0.values.contains(where: \.isFinite) }
        guard !series.isEmpty else { return nil }

        let isPolarized = series.contains { Self.spin(of: $0.label) == .up }
        let curves = series.map { entry -> Curve in
            let isDown = isPolarized && Self.spin(of: entry.label) == .down
            // Some programs already write spin down with negative values.
            let isPositive = !entry.values.contains { $0 < 0 }
            let values = isDown && isPositive ? entry.values.map { -$0 } : entry.values
            let name = Self.name(of: entry.label)
            return Curve(name: name, isTotal: name == Self.totalName, values: values)
        }
        self.energies = energies
        self.curves = curves
        energyRange = Double(energies[0])...Double(energies[energies.count - 1])
        unit = Self.unit(dos.metadata)
        hasSpinDown = curves.contains { $0.values.contains { $0 < 0 } }
        paletteIndices = Self.paletteIndices(for: curves)
    }

    var names: [String] {
        var names: [String] = []
        for curve in curves where !names.contains(curve.name) { names.append(curve.name) }
        return names
    }

    func color(of name: String, theme: PlotTheme) -> NSColor {
        guard let index = paletteIndices[name] else { return theme.ink }
        return theme.series[index % theme.series.count]
    }

    /// Beyond the palette, dashes keep the curves apart.
    func dash(of name: String) -> [CGFloat] {
        guard let index = paletteIndices[name], index >= PlotTheme.light.series.count else { return [] }
        return [5, 2.5]
    }

    /// The densities that occur at the shown energies, together with zero.
    func densities(from lowest: Float, to highest: Float) -> ClosedRange<Double> {
        var range: ClosedRange<Float> = 0...0
        for curve in curves {
            for (energy, value) in zip(energies, curve.values)
            where value.isFinite && energy >= lowest && energy <= highest {
                range = min(range.lowerBound, value)...max(range.upperBound, value)
            }
        }
        guard range.lowerBound < range.upperBound else { return 0...1 }
        let room = (Double(range.upperBound) - Double(range.lowerBound)) * 0.06
        let lower = range.lowerBound < 0 ? Double(range.lowerBound) - room : 0
        let upper = range.upperBound > 0 ? Double(range.upperBound) + room : 0
        return lower...upper
    }

    /// The value of a curve between its samples, or nil outside them.
    func value(of curve: Curve, at energy: Float) -> Float? {
        guard let first = energies.first, let last = energies.last, energy >= first, energy <= last else { return nil }
        var low = 0
        var high = energies.count - 1
        while high - low > 1 {
            let middle = (low + high) / 2
            if energies[middle] <= energy { low = middle } else { high = middle }
        }
        let share = (energy - energies[low]) / (energies[high] - energies[low])
        let value = curve.values[low] + (curve.values[high] - curve.values[low]) * share
        return value.isFinite ? value : nil
    }

    // MARK: - Names

    static let totalName = "Total"

    private enum Spin { case up, down }

    private static func spin(of label: String) -> Spin? {
        let words = label.lowercased().split(separator: " ")
        if words.contains("up") { return .up }
        return words.contains("down") || words.contains("dw") ? .down : nil
    }

    /// The label without the spin: "Fe d" from "Fe d up".
    private static func name(of label: String) -> String {
        let words = label.split(separator: " ").filter { !["up", "down", "dw"].contains($0.lowercased()) }
        let name = words.joined(separator: " ")
        return ["", "DOS", "Total DOS"].contains(name) ? totalName : name
    }

    /// An orbital keeps its colour in every plot, as long as no other curve has the same orbital.
    private static func paletteIndices(for curves: [Curve]) -> [String: Int] {
        var names: [String] = []
        for curve in curves where !names.contains(curve.name) { names.append(curve.name) }
        guard names.count > 1 else { return [names[0]: 0] }
        let projected = names.filter { $0 != totalName }
        let orbitals = projected.map(DOSOrbitalColoring.paletteIndex(of:))
        let isDistinct = orbitals.allSatisfy { $0 != nil } && Set(orbitals).count == projected.count
        var indices: [String: Int] = [:]
        for (position, name) in projected.enumerated() {
            indices[name] = isDistinct ? orbitals[position] ?? position : position
        }
        return indices
    }

    private static func unit(_ metadata: DOSMetadata) -> String {
        let label = metadata.unitLabel
        // Brackets inside the brackets of the title are hard to read.
        return label.replacingOccurrences(of: "/(eV·", with: "/eV/").replacingOccurrences(of: ")", with: "")
    }
}
