import AppKit

/// Energy (in eV as calculated) and density of states at the pointer.
struct DOSCursorInfo: Equatable {
    var energy: Float
    var dosValue: Float
}

/// Density of states. The energy is on the vertical axis, so that the plot can stand beside a band
/// structure; spin down is drawn to the left of zero.
final class DOSGrapherView: EnergyPlotView {
    var densityOfStates: DensityOfStates? {
        didSet {
            plot = densityOfStates.flatMap { DOSPlot($0) }
            shownDensities = nil
            dataDidChange()
        }
    }
    var onCursor: ((DOSCursorInfo?) -> Void)?

    private var plot: DOSPlot?
    private var shownDensities: (energies: ClosedRange<Double>, densities: ClosedRange<Double>)?

    override var dataEnergies: ClosedRange<Double>? { plot?.energyRange }
    override var fermiEnergy: Float? { densityOfStates?.fermiEnergy }

    override var header: PlotHeader {
        guard let plot else { return PlotHeader() }
        let names = plot.names
        let theme = self.theme
        let entries = names.count < 2 ? [] : names.map {
            PlotHeader.Entry(name: $0, color: plot.color(of: $0, theme: theme), dash: plot.dash(of: $0))
        }
        return PlotHeader(entries: entries)
    }

    /// Beside a band structure, the plot has no labels of its own at the left.
    override var sideMargins: CGFloat { neighbour == nil ? super.sideMargins : 24 }

    /// The calculated energy and the density of the first curve at a point of the view, or nil
    /// outside the axes.
    func dataAtViewPoint(_ point: NSPoint) -> DOSCursorInfo? {
        values(at: point).flatMap { info(at: $0.y) }
    }

    private func info(at shownEnergy: Double) -> DOSCursorInfo? {
        guard let plot, let first = plot.curves.first else { return nil }
        let energy = Float(shownEnergy) + fermiShift
        return DOSCursorInfo(energy: energy, dosValue: abs(plot.value(of: first, at: energy) ?? 0))
    }

    override func pointerMoved(to values: (x: Double, y: Double)?) -> String {
        guard let values, let plot, let info = info(at: values.y) else {
            onCursor?(nil)
            return ""
        }
        onCursor?(info)
        // The curve that is closest to the pointer at this energy.
        let candidates = plot.curves.compactMap { curve in
            plot.value(of: curve, at: info.energy).map { (curve: curve, value: $0) }
        }
        let energy = "\(PlotTicks.number(values.y, decimals: 3)) eV"
        guard let nearest = candidates.min(by: { abs(Double($0.value) - values.x) < abs(Double($1.value) - values.x) }) else {
            return energy
        }
        let name = plot.names.count > 1 ? "\(nearest.curve.name) " : ""
        return "\(energy) · \(name)\(Self.density(abs(nearest.value))) \(plot.unit)"
    }

    private static func density(_ value: Float) -> String {
        guard value > 0 else { return "0" }
        let digits = 3 - Int(floor(log10(Double(value)))) - 1
        return PlotTicks.number(Double(value), decimals: min(8, max(0, digits)))
    }

    override func makeFrame() -> PlotFrame? {
        guard let plot else { return nil }
        let theme = self.theme
        let area = layoutArea
        let top = headerHeight(theme: theme)
        let height = area.height - top - PlotFrame.bottomMargin
        guard height > 30, let energies = energyAxis(height: height) else { return nil }
        let left = neighbour == nil ? PlotFrame.leftMargin(for: energies, theme: theme) : 8
        let right: CGFloat = 28
        let width = area.width - left - right
        guard width > 30 else { return nil }
        var densities = PlotAxis(range: densities(plot, at: energies.range), title: "DOS", unit: plot.unit,
                                 length: width, spacing: 64)
        if plot.hasSpinDown { densities = Self.mirrored(densities, theme: theme, width: width) }
        return PlotFrame(rect: CGRect(x: left, y: top, width: width, height: height), x: densities, y: energies,
                         theme: theme, showsYLabels: neighbour == nil)
    }

    /// Counts away from zero on both sides, and says which side belongs to which spin.
    private static func mirrored(_ axis: PlotAxis, theme: PlotTheme, width: CGFloat) -> PlotAxis {
        let marks = axis.marks.map {
            PlotAxis.Mark(value: $0.value, label: $0.label.replacingOccurrences(of: "−", with: ""))
        }
        let words = "← spin down     \(axis.title)     spin up →"
        let title = theme.title(words).size.width <= width ? words : "↓   \(axis.title)   ↑"
        return PlotAxis(range: axis.range, marks: marks, title: title)
    }

    /// The horizontal axis follows the shown energies, so that a window around the gap fills the plot.
    private func densities(_ plot: DOSPlot, at energies: ClosedRange<Double>) -> ClosedRange<Double> {
        if let shownDensities, shownDensities.energies == energies { return shownDensities.densities }
        let zero = Double(fermiShift)
        let range = plot.densities(from: Float(energies.lowerBound + zero), to: Float(energies.upperBound + zero))
        shownDensities = (energies, range)
        return range
    }

    // MARK: - Drawing

    override func drawPlot(in area: CGRect, theme: PlotTheme, context: CGContext) {
        guard let plot else {
            drawMessage(densityOfStates == nil ? "No density of states" : "This density of states has no valid values",
                        in: area, theme: theme)
            return
        }
        guard let frame = makeFrame() else { return }
        header.draw(above: frame.rect, theme: theme)
        frame.drawGrid(vertical: true, horizontal: true)
        context.saveGState()
        context.clip(to: frame.rect)
        for curve in plot.curves { drawCurve(curve, of: plot, in: frame, context: context) }
        context.restoreGState()
        if plot.hasSpinDown {
            PlotLine.draw(from: frame.place(0, frame.y.range.lowerBound), to: frame.place(0, frame.y.range.upperBound),
                          color: theme.axis, width: 1)
        }
        if let fermi = fermiEnergy { frame.drawLevel(shown(fermi), name: neighbour == nil ? "E_{F}" : "") }
        frame.drawAxes()
    }

    private func drawCurve(_ curve: DOSPlot.Curve, of plot: DOSPlot, in frame: PlotFrame, context: CGContext) {
        let color = plot.color(of: curve.name, theme: frame.theme)
        for points in outline(of: curve, energies: plot.energies, in: frame) where points.count > 1 {
            if curve.isTotal || plot.names.count == 1, let first = points.first, let last = points.last {
                let zero = frame.horizontal(0)
                context.addLines(between: [CGPoint(x: zero, y: first.y)] + points + [CGPoint(x: zero, y: last.y)])
                context.closePath()
                context.setFillColor(color.withAlphaComponent(0.12).cgColor)
                context.fillPath()
            }
            context.addLines(between: points)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(1.5)
            context.setLineJoin(.round)
            context.setLineDash(phase: 0, lengths: plot.dash(of: curve.name))
            context.strokePath()
        }
        context.setLineDash(phase: 0, lengths: [])
    }

    /// The curve in the plot, in pieces between missing values. Many samples in the same place are
    /// replaced by the first, the smallest, the largest and the last one, which look the same.
    private func outline(of curve: DOSPlot.Curve, energies: [Float], in frame: PlotFrame) -> [[CGPoint]] {
        var pieces: [[CGPoint]] = []
        var piece: [CGPoint] = []
        var bucket: [CGPoint] = []
        func closeBucket() {
            guard let first = bucket.first, let last = bucket.last else { return }
            if bucket.count <= 4 {
                piece += bucket
            } else {
                let ends = bucket.indices.sorted { bucket[$0].x < bucket[$1].x }
                piece += [first] + [ends[0], ends[ends.count - 1]].sorted().map { bucket[$0] } + [last]
            }
            bucket = []
        }
        for (energy, value) in zip(energies, curve.values) {
            guard value.isFinite else {
                closeBucket()
                if !piece.isEmpty { pieces.append(piece) }
                piece = []
                continue
            }
            let point = frame.place(Double(value), shown(energy))
            if let first = bucket.first, abs(first.y - point.y) > 0.25 { closeBucket() }
            bucket.append(point)
        }
        closeBucket()
        if !piece.isEmpty { pieces.append(piece) }
        return pieces
    }
}
