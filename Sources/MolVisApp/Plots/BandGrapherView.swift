import AppKit

/// Energy (in eV as calculated) and distance along the path at the pointer.
struct BandCursorInfo: Equatable {
    var energy: Float
    var kDistance: Float
}

/// Band structure along a path in reciprocal space. Bands on a mesh have no path: they are shown as
/// the range of energies that each band covers.
final class BandGrapherView: EnergyPlotView {
    var bandStructure: BandStructure? {
        didSet {
            prepared = nil
            dataDidChange()
        }
    }
    /// K-points to mark in addition to the ones with a name.
    var highSymmetryIndices: [Int] = [] {
        didSet {
            guard highSymmetryIndices != oldValue else { return }
            prepared = nil
            needsDisplay = true
        }
    }
    var onCursor: ((BandCursorInfo?) -> Void)?

    private var prepared: BandPlot?

    private var plot: BandPlot? {
        if let prepared { return prepared }
        prepared = bandStructure.flatMap { BandPlot($0, marking: highSymmetryIndices) }
        return prepared
    }

    override var dataEnergies: ClosedRange<Double>? { plot?.energies }
    override var fermiEnergy: Float? { bandStructure?.fermiEnergy }

    override var header: PlotHeader {
        guard let plot else { return PlotHeader() }
        var header = PlotHeader(entries: [], note: plot.note)
        if plot.spinCount == 2 {
            let colors = theme.spin
            header.entries = [PlotHeader.Entry(name: "Spin up", color: colors[0]),
                              PlotHeader.Entry(name: "Spin down", color: colors[1], dash: Self.spinDownDash)]
        }
        return header
    }

    private static let spinDownDash: [CGFloat] = [5, 2.5]

    /// The calculated energy in eV at a point of the view, or nil outside the axes.
    func energyAtViewPoint(_ point: NSPoint) -> Float? {
        values(at: point).map { Float($0.y) + fermiShift }
    }

    override func pointerMoved(to values: (x: Double, y: Double)?) -> String {
        guard let values, let plot else {
            onCursor?(nil)
            return ""
        }
        let energy = Float(values.y) + fermiShift
        onCursor?(BandCursorInfo(energy: energy, kDistance: Float(plot.path == nil ? 0 : values.x)))
        let text = "\(PlotTicks.number(values.y, decimals: 3)) eV"
        guard let state = plot.state(closestTo: energy, at: values.x) else { return text }
        return "\(text) · \(state.name) at \(PlotTicks.number(shown(state.energy), decimals: 3)) eV"
    }

    override func makeFrame() -> PlotFrame? {
        guard let plot else { return nil }
        let theme = self.theme
        let area = layoutArea
        let top = headerHeight(theme: theme)
        let height = area.height - top - PlotFrame.bottomMargin
        guard height > 30, let energies = energyAxis(height: height) else { return nil }
        let left = PlotFrame.leftMargin(for: energies, theme: theme)
        // The last name stands under the right end, so half of it needs room there.
        let lastName = theme.name(plot.path?.marks.last?.name ?? "").size.width / 2 + 6
        let right = max(plot.bands.fermiEnergy == nil ? 16 : 28, lastName)
        let width = area.width - left - right
        guard width > 30 else { return nil }
        let rect = CGRect(x: left, y: top, width: width, height: height)
        return PlotFrame(rect: rect, x: plot.horizontalAxis(length: width), y: energies, theme: theme)
    }

    // MARK: - Drawing

    override func drawPlot(in area: CGRect, theme: PlotTheme, context: CGContext) {
        guard let plot else {
            drawMessage(bandStructure == nil ? "No band structure" : "This band structure has no valid energies",
                        in: area, theme: theme)
            return
        }
        guard let frame = makeFrame() else { return }
        header.draw(above: frame.rect, theme: theme)
        frame.drawGrid(vertical: plot.path != nil, horizontal: true)
        context.saveGState()
        context.clip(to: frame.rect)
        if let path = plot.path {
            drawBands(plot, along: path, in: frame, context: context)
        } else {
            drawRanges(plot, in: frame, context: context)
        }
        drawGapEdges(plot, in: frame, context: context)
        context.restoreGState()
        if let fermi = plot.bands.fermiEnergy { frame.drawLevel(shown(fermi), name: "E_{F}") }
        frame.drawAxes()
    }

    private func color(of channel: Int, theme: PlotTheme) -> NSColor { theme.spin[min(channel, 1)] }

    private func drawBands(_ plot: BandPlot, along path: BandPath, in frame: PlotFrame, context: CGContext) {
        let places = path.positions.map(frame.horizontal)
        context.setLineJoin(.round)
        context.setLineWidth(plot.bandCount > 60 ? 1 : 1.5)
        for channel in 0..<plot.spinCount {
            context.setStrokeColor(color(of: channel, theme: frame.theme).cgColor)
            context.setLineDash(phase: 0, lengths: channel == 0 ? [] : Self.spinDownDash)
            for band in 0..<plot.bandCount {
                guard let extent = plot.extents[channel][band],
                      shown(extent.upperBound) >= frame.y.range.lowerBound,
                      shown(extent.lowerBound) <= frame.y.range.upperBound else { continue }
                for stretch in path.stretches {
                    for piece in plot.finitePieces(channel: channel, band: band, within: stretch) {
                        context.addLines(between: piece.map {
                            CGPoint(x: places[$0], y: frame.vertical(shown(plot.energy(channel, band, $0))))
                        })
                    }
                }
                context.strokePath()
            }
        }
        context.setLineDash(phase: 0, lengths: [])
    }

    /// One bar per band, from its lowest to its highest energy.
    private func drawRanges(_ plot: BandPlot, in frame: PlotFrame, context: CGContext) {
        let slot = frame.horizontal(1) - frame.horizontal(0)
        let width = min(22, slot * 0.72) / CGFloat(plot.spinCount)
        for channel in 0..<plot.spinCount {
            context.setFillColor(color(of: channel, theme: frame.theme).cgColor)
            for band in 0..<plot.bandCount {
                guard let extent = plot.extents[channel][band] else { continue }
                let top = frame.vertical(shown(extent.upperBound))
                let bottom = frame.vertical(shown(extent.lowerBound))
                let offset = (CGFloat(channel) - CGFloat(plot.spinCount) / 2) * width
                // A band without width is still a level.
                let height = max(2, bottom - top)
                let bar = CGRect(x: frame.horizontal(Double(band + 1)) + offset, y: (top + bottom - height) / 2,
                                 width: max(0.5, width - 1), height: height)
                context.fill(bar)
            }
        }
    }

    /// Marks the highest occupied and the lowest empty state.
    private func drawGapEdges(_ plot: BandPlot, in frame: PlotFrame, context: CGContext) {
        guard let gap = plot.gap, !gap.isMetallic, let path = plot.path else { return }
        for (index, energy) in [(gap.vbmKPointIndex, gap.vbm), (gap.cbmKPointIndex, gap.cbm)] {
            let place = frame.place(path.positions[index % path.positions.count], shown(energy))
            let circle = CGRect(x: place.x - 4, y: place.y - 4, width: 8, height: 8)
            context.setFillColor(frame.theme.ink.cgColor)
            context.fillEllipse(in: circle)
            context.setStrokeColor((frame.theme.background ?? .white).cgColor)
            context.setLineWidth(1)
            context.strokeEllipse(in: circle)
        }
    }
}

/// A band structure prepared for drawing. Preparing it once keeps drawing fast.
struct BandPlot {
    let bands: BandStructure
    /// Nil for a mesh and other k-points that do not follow a path.
    let path: BandPath?
    let spinCount: Int
    let bandCount: Int
    /// The energies of all bands with a margin.
    let energies: ClosedRange<Double>
    /// Lowest and highest energy of each band in each spin channel, nil without a finite one.
    let extents: [[ClosedRange<Float>?]]
    let gap: BandGapResult?
    /// The gap, or why there are no curves.
    let note: String
    private let kPointCount: Int
    /// Energies by spin channel, band and k-point.
    private let values: [Float]

    /// Nil without any finite energy.
    init?(_ bands: BandStructure, marking indices: [Int] = []) {
        guard bands.hasValidChannelLayout, bands.nBands > 0 else { return nil }
        let kPointCount = bands.kPointsPerSpin
        let bandCount = bands.nBands
        let spinCount = min(2, bands.nSpin)
        var values = [Float](repeating: .nan, count: spinCount * bandCount * kPointCount)
        for channel in 0..<spinCount {
            for k in 0..<kPointCount {
                let energies = bands.kPoints[channel * kPointCount + k].energies
                for band in 0..<min(bandCount, energies.count) {
                    values[(channel * bandCount + band) * kPointCount + k] = energies[band]
                }
            }
        }
        guard let energies = PlotRange.covering(values) else { return nil }
        self.bands = bands
        self.kPointCount = kPointCount
        self.bandCount = bandCount
        self.spinCount = spinCount
        self.values = values
        self.energies = energies
        extents = (0..<spinCount).map { channel in
            (0..<bandCount).map { band in
                let start = (channel * bandCount + band) * kPointCount
                return Self.extent(of: values[start..<(start + kPointCount)])
            }
        }
        path = BandPath(bands, marking: indices)
        gap = BandAnalysis.bandGap(bands)
        note = Self.note(bands, path: path, gap: gap)
    }

    func energy(_ channel: Int, _ band: Int, _ k: Int) -> Float {
        values[(channel * bandCount + band) * kPointCount + k]
    }

    /// The parts of a band without missing values, so that one of them does not hide the band.
    func finitePieces(channel: Int, band: Int, within stretch: Range<Int>) -> [Range<Int>] {
        guard stretch.contains(where: { !energy(channel, band, $0).isFinite }) else { return [stretch] }
        var pieces: [Range<Int>] = []
        var start: Int?
        for k in stretch {
            if energy(channel, band, k).isFinite {
                start = start ?? k
            } else if let first = start {
                pieces.append(first..<k)
                start = nil
            }
        }
        if let first = start { pieces.append(first..<stretch.upperBound) }
        return pieces.filter { $0.count > 1 }
    }

    /// The band with the energy closest to `target` at a place on the horizontal axis.
    func state(closestTo target: Float, at position: Double) -> (name: String, energy: Float)? {
        guard let path else { return nil }
        let k = path.index(closestTo: position)
        var best: (channel: Int, band: Int, energy: Float)?
        for channel in 0..<spinCount {
            for band in 0..<bandCount {
                let energy = self.energy(channel, band, k)
                guard energy.isFinite else { continue }
                if let current = best, abs(current.energy - target) <= abs(energy - target) { continue }
                best = (channel, band, energy)
            }
        }
        guard let best else { return nil }
        let spin = spinCount == 1 ? "" : (best.channel == 0 ? " ↑" : " ↓")
        return ("band \(best.band + 1)\(spin)", best.energy)
    }

    func horizontalAxis(length: CGFloat) -> PlotAxis {
        if let path {
            return PlotAxis(range: 0...(path.positions.last ?? 1),
                            marks: path.marks.map { PlotAxis.Mark(value: $0.position, label: $0.name) }, title: "")
        }
        let range = 0.5...(Double(bandCount) + 0.5)
        let ticks = PlotTicks(from: range.lowerBound, to: range.upperBound, about: max(2, Int(length / 60)))
        let whole = ticks.values.filter { $0 >= 1 && $0.rounded() == $0 }
        return PlotAxis(range: range, marks: whole.map { PlotAxis.Mark(value: $0, label: String(Int($0))) }, title: "Band")
    }

    private static func extent(of values: ArraySlice<Float>) -> ClosedRange<Float>? {
        let finite = values.filter(\.isFinite)
        guard let lowest = finite.min(), let highest = finite.max() else { return nil }
        return lowest...highest
    }

    private static func note(_ bands: BandStructure, path: BandPath?, gap: BandGapResult?) -> String {
        guard path != nil else {
            let count = bands.kPointsPerSpin
            if count == 1 { return "One k-point: each line is an energy level" }
            let kind = bands.isMesh ? "a mesh" : "a list"
            return "The \(count) k-points are \(kind), not a path: each bar spans the energies of one band"
        }
        guard let gap else { return "" }
        guard !gap.isMetallic else { return "Metallic: bands cross E_{F}" }
        let size = "\(gap.isDirect ? "Direct" : "Indirect") gap \(PlotTicks.number(Double(gap.gap), decimals: 3)) eV"
        // Then it differs a little from the gap that the program found on the mesh.
        return bands.isInterpolated ? "\(size), interpolated between k-points" : size
    }
}
