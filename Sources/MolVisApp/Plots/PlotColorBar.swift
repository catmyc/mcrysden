import AppKit

/// A straight line in a plot.
enum PlotLine {
    static func draw(from start: CGPoint, to end: CGPoint, color: NSColor, width: CGFloat, dash: [CGFloat] = []) {
        let path = NSBezierPath()
        path.lineWidth = width
        if !dash.isEmpty { path.setLineDash(dash, count: dash.count, phase: 0) }
        path.move(to: start)
        path.line(to: end)
        color.setStroke()
        path.stroke()
    }
}

/// The colours of a colour map with the values they stand for. High values are at the top.
struct PlotColorBar {
    /// The coloured part. The numbers stand at its right, the title above it.
    let rect: CGRect
    let range: ClosedRange<Double>
    let colormap: Colormap
    let title: String
    let unit: String
    /// A value with a name of its own, such as the Fermi level.
    var marked: (value: Double, name: String)?
    /// Values to mark across the bar, such as those of contour lines.
    var lines: [Double] = []
    let theme: PlotTheme

    func draw(in context: CGContext) {
        drawColors(in: context)
        for value in lines {
            let y = position(of: value)
            PlotLine.draw(from: CGPoint(x: rect.minX, y: y), to: CGPoint(x: rect.maxX, y: y),
                          color: NSColor.white.withAlphaComponent(0.7), width: 0.75)
        }
        let border = NSBezierPath(rect: rect)
        border.lineWidth = 0.75
        theme.axis.setStroke()
        border.stroke()

        var placer = PlotLabelPlacer()
        if let marked, range.contains(marked.value) {
            drawValue(marked.value, theme.name(marked.name), color: theme.ink, across: true, &placer)
        }
        let ticks = PlotTicks(from: range.lowerBound, to: range.upperBound, about: 5)
        for value in ticks.values {
            drawValue(value, theme.tick(ticks.label(value)), color: theme.axis, across: false, &placer)
        }
        let units = [ticks.factor, unit].filter { !$0.isEmpty }.joined(separator: " ")
        let heading = title.isEmpty ? (units.isEmpty ? "" : "× \(units)") : (units.isEmpty ? title : "\(title) (\(units))")
        theme.title(heading).draw(at: CGPoint(x: rect.minX, y: rect.minY - 6), anchor: CGPoint(x: 0, y: 1))
    }

    private func position(of value: Double) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        let share = span > 0 ? (value - range.lowerBound) / span : 0.5
        return rect.maxY - rect.height * CGFloat(share)
    }

    private func drawValue(_ value: Double, _ text: PlotText, color: NSColor, across: Bool,
                           _ placer: inout PlotLabelPlacer) {
        let place = CGPoint(x: rect.maxX, y: position(of: value))
        let label = CGPoint(x: place.x + 7, y: place.y)
        let anchor = CGPoint(x: 0, y: 0.5)
        guard placer.take(text.frame(at: label, anchor: anchor)) else { return }
        PlotLine.draw(from: CGPoint(x: across ? rect.minX : place.x, y: place.y), to: CGPoint(x: place.x + 4, y: place.y),
                      color: color, width: across ? 1.5 : 1)
        text.draw(at: label, anchor: anchor)
    }

    private func drawColors(in context: CGContext) {
        let steps = 32
        var components: [CGFloat] = []
        var places: [CGFloat] = []
        for step in 0...steps {
            let share = Float(step) / Float(steps)
            let color = colormap.rgb(share)
            components += [CGFloat(color.x), CGFloat(color.y), CGFloat(color.z), 1]
            places.append(CGFloat(share))
        }
        guard let gradient = CGGradient(colorSpace: CGColorSpaceCreateDeviceRGB(), colorComponents: components,
                                        locations: places, count: places.count) else { return }
        context.saveGState()
        context.clip(to: rect)
        context.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.maxY),
                                   end: CGPoint(x: rect.minX, y: rect.minY), options: [])
        context.restoreGState()
    }
}
