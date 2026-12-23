import AppKit

/// Powder diffraction diagram: the relative intensity over the scattering angle 2θ, as the profile
/// that an instrument would record and as one line per reflection.
final class PowderXRDGrapherView: PlotView {
    var pattern: XRDPattern? {
        didSet { needsDisplay = true }
    }
    /// Writes the Miller indices above the peaks, as far as they fit.
    var showLabels = true {
        didSet { needsDisplay = true }
    }

    override func drawPlot(in area: CGRect, theme: PlotTheme, context: CGContext) {
        guard let pattern else {
            drawMessage("No diffraction pattern", in: area, theme: theme)
            return
        }
        guard pattern.isAvailable else {
            drawMessage(pattern.unavailableReason ?? "No diffraction pattern", in: area, theme: theme)
            return
        }
        guard !pattern.peaks.isEmpty, pattern.maxTwoTheta.isFinite, pattern.maxTwoTheta > 0 else {
            drawMessage("No reflections up to the largest 2θ", in: area, theme: theme)
            return
        }
        let header = PlotHeader(entries: [PlotHeader.Entry(name: "Profile", color: theme.series[0]),
                                          PlotHeader.Entry(name: "Reflections", color: theme.series[1])],
                                note: Self.source(of: pattern))
        guard let frame = makeFrame(pattern, header: header, in: area, theme: theme) else { return }
        let profile = Self.profile(of: pattern)
        header.draw(above: frame.rect, theme: theme)
        frame.drawGrid(vertical: false, horizontal: true)
        context.saveGState()
        context.clip(to: frame.rect)
        drawProfile(profile, in: frame, context: context)
        for peak in pattern.peaks {
            PlotLine.draw(from: frame.place(Double(peak.twoTheta), 0),
                          to: frame.place(Double(peak.twoTheta), Double(peak.relativeIntensity)),
                          color: theme.series[1], width: 1.25)
        }
        context.restoreGState()
        if showLabels { drawIndices(of: pattern.peaks, above: profile, in: frame) }
        frame.drawAxes()
    }

    private func makeFrame(_ pattern: XRDPattern, header: PlotHeader, in area: CGRect, theme: PlotTheme) -> PlotFrame? {
        let top = header.height(for: area.width - PlotHeader.sideMargins, theme: theme)
        let height = area.height - top - PlotFrame.bottomMargin
        guard height > 30 else { return nil }
        // Room above 100 % for the indices of the strongest peak; the scale still ends at 100.
        let scale = PlotAxis(range: 0...100, title: "Relative intensity", unit: "%", length: height, spacing: 52)
        let intensities = PlotAxis(range: 0...(showLabels ? 112 : 104), marks: scale.marks, title: scale.title)
        let left = PlotFrame.leftMargin(for: intensities, theme: theme)
        let width = area.width - left - 20
        guard width > 30 else { return nil }
        let angles = PlotAxis(range: 0...Double(pattern.maxTwoTheta), title: "2θ", unit: "°", length: width, spacing: 64)
        return PlotFrame(rect: CGRect(x: left, y: top, width: width, height: height), x: angles, y: intensities, theme: theme)
    }

    private typealias Profile = [(twoTheta: Float, intensity: Float)]

    /// The profile in percent of its highest point, as the lines are in percent of the strongest one.
    private static func profile(of pattern: XRDPattern) -> Profile {
        let points = pattern.curve.filter { $0.twoTheta.isFinite && $0.intensity.isFinite }
        guard let highest = points.map(\.intensity).max(), highest > 0 else { return [] }
        return points.map { ($0.twoTheta, $0.intensity / highest * 100) }
    }

    private func drawProfile(_ profile: Profile, in frame: PlotFrame, context: CGContext) {
        let points = profile.map { frame.place(Double($0.twoTheta), Double($0.intensity)) }
        guard points.count > 1 else { return }
        let ends = [CGPoint(x: points[points.count - 1].x, y: frame.rect.maxY), CGPoint(x: points[0].x, y: frame.rect.maxY)]
        context.addLines(between: points + ends)
        context.closePath()
        context.setFillColor(frame.theme.series[0].withAlphaComponent(0.12).cgColor)
        context.fillPath()
        context.addLines(between: points)
        context.setStrokeColor(frame.theme.series[0].cgColor)
        context.setLineWidth(1.5)
        context.setLineJoin(.round)
        context.strokePath()
    }

    /// The strongest peaks choose their place first. Each label stands above everything that the
    /// profile shows below it.
    private func drawIndices(of peaks: [XRDPeak], above profile: Profile, in frame: PlotFrame) {
        var placer = PlotLabelPlacer()
        for peak in peaks.sorted(by: { $0.relativeIntensity > $1.relativeIntensity }) {
            let text = frame.theme.tick(Self.indices(of: peak))
            let half = text.size.width / 2
            let x = min(frame.rect.maxX - half - 2, max(frame.rect.minX + half + 2, frame.horizontal(Double(peak.twoTheta))))
            let covered = (x - half)...(x + half)
            let below = profile.lazy.filter { covered.contains(frame.horizontal(Double($0.twoTheta))) }.map(\.intensity)
            let lines = peaks.lazy.filter { covered.contains(frame.horizontal(Double($0.twoTheta))) }.map(\.relativeIntensity)
            let highest = max(below.max() ?? 0, lines.max() ?? 0)
            let place = CGPoint(x: x, y: frame.vertical(Double(highest)) - 4)
            let anchor = CGPoint(x: 0.5, y: 1)
            let box = text.frame(at: place, anchor: anchor)
            guard box.minY >= frame.rect.minY, placer.take(box, gap: 4) else { continue }
            text.draw(at: place, anchor: anchor)
        }
    }

    /// The Miller indices with bars over negative ones. Planes that share a peak are joined.
    private static func indices(of peak: XRDPeak) -> String {
        let shown = peak.hklLabels.prefix(2).map { label in
            label.split(separator: " ").map { index -> String in
                guard index.hasPrefix("-") else { return String(index) }
                return index.dropFirst().map { "\($0)\u{0304}" }.joined()
            }.joined(separator: " ")
        }
        return shown.joined(separator: ", ") + (peak.hklLabels.count > 2 ? ", …" : "")
    }

    private static func source(of pattern: XRDPattern) -> String {
        let name = PowderXRD.wavelengthOptions.first { abs($0.wavelength - pattern.wavelength) < 1e-4 }?.name
        let wavelength = "λ = \(PlotTicks.number(Double(pattern.wavelength), decimals: 4)) Å"
        return [name, wavelength].compactMap { $0 }.joined(separator: ", ")
    }
}
