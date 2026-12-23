import AppKit

/// One axis of a plot: the part of the data it shows, its ticks and its title.
struct PlotAxis {
    struct Mark {
        let value: Double
        let label: String
    }

    let range: ClosedRange<Double>
    let marks: [Mark]
    let title: String

    init(range: ClosedRange<Double>, marks: [Mark], title: String) {
        self.range = range
        self.marks = marks
        self.title = title
    }

    /// Round ticks, about `spacing` apart on an axis of this `length`. A power of ten that all
    /// labels share moves into the title, in front of the unit.
    init(range: ClosedRange<Double>, title: String, unit: String, length: CGFloat, spacing: CGFloat) {
        let count = max(2, Int(length / spacing))
        let ticks = PlotTicks(from: range.lowerBound, to: range.upperBound, about: count)
        let units = [ticks.factor, unit].filter { !$0.isEmpty }.joined(separator: " ")
        self.init(range: range, marks: ticks.values.map { Mark(value: $0, label: ticks.label($0)) },
                  title: units.isEmpty ? title : "\(title) (\(units))")
    }

    /// 0 at the lower end of the axis, 1 at the upper end.
    func share(of value: Double) -> CGFloat {
        CGFloat((value - range.lowerBound) / (range.upperBound - range.lowerBound))
    }
}

/// The box of a plot with its two axes. The margins follow from the labels, so none is cut off.
struct PlotFrame {
    let rect: CGRect
    let x: PlotAxis
    let y: PlotAxis
    let theme: PlotTheme
    /// Off for the right one of two plots that share their vertical axis.
    var showsYLabels = true

    /// Room for the labels and the title under a plot. It is the same for every plot, so that two
    /// plots side by side end at the same height.
    static let bottomMargin: CGFloat = 46

    static func leftMargin(for axis: PlotAxis, theme: PlotTheme) -> CGFloat {
        widestLabel(of: axis, theme: theme) + 40
    }

    private static func widestLabel(of axis: PlotAxis, theme: PlotTheme) -> CGFloat {
        axis.marks.map { theme.tick($0.label).size.width }.max() ?? 0
    }

    func place(_ xValue: Double, _ yValue: Double) -> CGPoint {
        CGPoint(x: horizontal(xValue), y: vertical(yValue))
    }

    func horizontal(_ value: Double) -> CGFloat { rect.minX + rect.width * x.share(of: value) }

    func vertical(_ value: Double) -> CGFloat { rect.maxY - rect.height * y.share(of: value) }

    /// The values at a point inside the box.
    func values(at point: CGPoint) -> (x: Double, y: Double)? {
        guard rect.width > 0, rect.height > 0, rect.insetBy(dx: -0.5, dy: -0.5).contains(point) else { return nil }
        let xShare = Double((point.x - rect.minX) / rect.width)
        let yShare = Double((rect.maxY - point.y) / rect.height)
        let xValue = x.range.lowerBound + xShare * (x.range.upperBound - x.range.lowerBound)
        let yValue = y.range.lowerBound + yShare * (y.range.upperBound - y.range.lowerBound)
        return (xValue, yValue)
    }

    // MARK: - Drawing

    func drawGrid(vertical isVertical: Bool, horizontal isHorizontal: Bool) {
        if isVertical {
            for mark in x.marks where isInside(mark.value, of: x) {
                let place = horizontal(mark.value)
                PlotLine.draw(from: CGPoint(x: place, y: rect.minY), to: CGPoint(x: place, y: rect.maxY),
                              color: theme.grid, width: 0.75)
            }
        }
        if isHorizontal {
            for mark in y.marks where isInside(mark.value, of: y) {
                let place = vertical(mark.value)
                PlotLine.draw(from: CGPoint(x: rect.minX, y: place), to: CGPoint(x: rect.maxX, y: place),
                              color: theme.grid, width: 0.75)
            }
        }
    }

    private func isInside(_ value: Double, of axis: PlotAxis) -> Bool {
        let share = axis.share(of: value)
        return share > 0.001 && share < 0.999
    }

    /// The box, the ticks with their labels, and the titles.
    func drawAxes() {
        let box = NSBezierPath(rect: rect)
        box.lineWidth = 1
        theme.axis.setStroke()
        box.stroke()
        drawXLabels()
        drawYLabels()
    }

    /// Labels that would touch move into a second row.
    private func drawXLabels() {
        var placer = PlotLabelPlacer()
        let isNamed = x.title.isEmpty
        for mark in x.marks {
            let place = horizontal(mark.value)
            PlotLine.draw(from: CGPoint(x: place, y: rect.maxY), to: CGPoint(x: place, y: rect.maxY + 4),
                          color: theme.axis, width: 1)
            guard !mark.label.isEmpty else { continue }
            let text = isNamed ? theme.name(mark.label) : theme.tick(mark.label)
            for row in 0..<(isNamed ? 2 : 1) {
                let point = CGPoint(x: place, y: rect.maxY + 7 + CGFloat(row) * 16)
                let anchor = CGPoint(x: 0.5, y: 0)
                guard placer.take(text.frame(at: point, anchor: anchor)) else { continue }
                text.draw(at: point, anchor: anchor)
                break
            }
        }
        guard !x.title.isEmpty else { return }
        theme.title(x.title).draw(at: CGPoint(x: rect.midX, y: rect.maxY + Self.bottomMargin - 5),
                                  anchor: CGPoint(x: 0.5, y: 1))
    }

    private func drawYLabels() {
        for mark in y.marks {
            let place = vertical(mark.value)
            PlotLine.draw(from: CGPoint(x: rect.minX - 4, y: place), to: CGPoint(x: rect.minX, y: place),
                          color: theme.axis, width: 1)
            guard showsYLabels else { continue }
            theme.tick(mark.label).draw(at: CGPoint(x: rect.minX - 7, y: place), anchor: CGPoint(x: 1, y: 0.5))
        }
        guard showsYLabels, !y.title.isEmpty else { return }
        let title = theme.title(y.title)
        let distance = Self.widestLabel(of: y, theme: theme) + 14 + title.size.height / 2
        title.drawUpwards(at: CGPoint(x: rect.minX - distance, y: rect.midY))
    }

    /// A horizontal line with a name at its right end, such as the Fermi level.
    func drawLevel(_ value: Double, name: String) {
        guard y.range.contains(value) else { return }
        let place = vertical(value)
        PlotLine.draw(from: CGPoint(x: rect.minX, y: place), to: CGPoint(x: rect.maxX, y: place),
                      color: theme.quietInk, width: 1.25, dash: [6, 4])
        guard !name.isEmpty else { return }
        theme.name(name).draw(at: CGPoint(x: rect.maxX + 5, y: place), anchor: CGPoint(x: 0, y: 0.5))
    }
}

/// What stands above a plot: the names of its curves, and a note at the right or below them.
struct PlotHeader {
    struct Entry {
        let name: String
        let color: NSColor
        var dash: [CGFloat] = []
    }

    var entries: [Entry] = []
    var note = ""

    /// The room beside a plot that its axes may need. The header is planned before they are.
    static let sideMargins: CGFloat = 130
    private static let rowHeight: CGFloat = 18
    private static let sampleWidth: CGFloat = 28
    private static let gap: CGFloat = 16

    func height(for width: CGFloat, theme: PlotTheme) -> CGFloat {
        CGFloat(max(1, Layout(self, width: width, theme: theme).rowCount)) * Self.rowHeight + 12
    }

    /// Draws the header so that it ends at the top of a plot.
    func draw(above rect: CGRect, theme: PlotTheme) {
        let layout = Layout(self, width: rect.width, theme: theme)
        var middle = rect.minY - 4 - (CGFloat(layout.rowCount) - 0.5) * Self.rowHeight
        if layout.isNoteBesideEntries, let text = layout.note.first {
            text.draw(at: CGPoint(x: rect.maxX, y: middle), anchor: CGPoint(x: 1, y: 0.5))
        }
        for row in layout.rows {
            var x = rect.minX
            for entry in row {
                PlotLine.draw(from: CGPoint(x: x, y: middle), to: CGPoint(x: x + Self.sampleWidth, y: middle),
                              color: entry.color, width: 2, dash: entry.dash)
                let text = theme.title(entry.name)
                text.draw(at: CGPoint(x: x + Self.sampleWidth + 6, y: middle), anchor: CGPoint(x: 0, y: 0.5))
                x += Self.sampleWidth + 6 + text.size.width + Self.gap
            }
            middle += Self.rowHeight
        }
        guard !layout.isNoteBesideEntries else { return }
        for line in layout.note {
            line.draw(at: CGPoint(x: rect.minX, y: middle), anchor: CGPoint(x: 0, y: 0.5))
            middle += Self.rowHeight
        }
    }

    /// Breaks the entries and the note into rows.
    private struct Layout {
        var rows: [[Entry]] = []
        var note: [PlotText] = []
        var isNoteBesideEntries = false

        var rowCount: Int { rows.count + (isNoteBesideEntries ? 0 : note.count) }

        init(_ header: PlotHeader, width: CGFloat, theme: PlotTheme) {
            var used: CGFloat = 0
            for entry in header.entries {
                let needed = PlotHeader.sampleWidth + 6 + theme.title(entry.name).size.width
                if rows.isEmpty || used + needed > width {
                    rows.append([])
                    used = 0
                }
                rows[rows.count - 1].append(entry)
                used += needed + PlotHeader.gap
            }
            guard !header.note.isEmpty else { return }
            let whole = theme.title(header.note)
            isNoteBesideEntries = rows.count == 1 && used + whole.size.width <= width
            note = isNoteBesideEntries ? [whole] : Self.lines(of: header.note, width: width, theme: theme)
        }

        private static func lines(of text: String, width: CGFloat, theme: PlotTheme) -> [PlotText] {
            var lines: [PlotText] = []
            var line = ""
            for word in text.split(separator: " ") {
                let longer = line.isEmpty ? String(word) : "\(line) \(word)"
                if !line.isEmpty, theme.title(longer).size.width > width {
                    lines.append(theme.title(line))
                    line = String(word)
                } else {
                    line = longer
                }
            }
            return lines + [theme.title(line)]
        }
    }
}
