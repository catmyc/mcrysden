import AppKit
import simd

/// The box around the sheets of a band surface: the floor and the two walls behind them, the axes
/// along its lower edges and at its left, and the names of the corners and bands.
struct BandSurfaceFrame {
    let model: BandSurfaceModel
    let projection: BandSurfaceProjection
    let energyTicks: PlotTicks
    let isSeenFromAbove: Bool
    let theme: PlotTheme

    private let back: Int
    private let front: Int
    private let kTicks: [PlotTicks]
    private var labels = Labels()

    init(model: BandSurfaceModel, projection: BandSurfaceProjection, energyTicks: PlotTicks,
         isSeenFromAbove: Bool, theme: PlotTheme) {
        self.model = model
        self.projection = projection
        self.energyTicks = energyTicks
        self.isSeenFromAbove = isSeenFromAbove
        self.theme = theme
        let nearness = model.corners.map(projection.nearness)
        back = nearness.indices.min { nearness[$0] < nearness[$1] } ?? 0
        front = (back + 2) % 4
        kTicks = model.edgeLengths.map { PlotTicks(from: 0, to: $0, about: 4) }
        labels = makeLabels()
    }

    /// The two corners at the left and right end of the box.
    private var sides: (left: Int, right: Int) {
        let first = (back + 1) % 4
        let second = (back + 3) % 4
        let isFirstLeft = place(first, -1).x < place(second, -1).x
        return isFirstLeft ? (first, second) : (second, first)
    }

    /// The corner at the lower end of the picture.
    private var lowest: Int { isSeenFromAbove ? front : back }

    private func place(_ corner: Int, _ level: Float) -> CGPoint {
        projection.place(model.corners[corner % 4], height: level * model.halfHeight)
    }

    // MARK: - Box

    func drawBox(_ context: CGContext) {
        let plane: Float = isSeenFromAbove ? -1 : 1
        fill((0..<4).map { place($0, plane) })
        drawPlaneGrid(level: plane)
        let walls = [(back, back + 1), (back + 3, back)]
        for (start, end) in walls {
            fill([place(start, -1), place(end, -1), place(end, 1), place(start, 1)])
        }
        for energy in energyTicks.values {
            drawLevel(energy, walls: walls, color: theme.grid, width: 0.75, dash: [])
        }
        for (start, end) in walls {
            outline([place(start, -1), place(end, -1), place(end, 1), place(start, 1)])
        }
        outline((0..<4).map { place($0, plane) })
        if let energy = model.fermiEnergy {
            drawLevel(energy, walls: walls, color: theme.fermi, width: 1.25, dash: [6, 4])
        }
    }

    private func drawLevel(_ energy: Double, walls: [(Int, Int)], color: NSColor, width: CGFloat, dash: [CGFloat]) {
        let level = model.height(of: energy) / model.halfHeight
        for (start, end) in walls {
            line(from: place(start, level), to: place(end, level), color: color, width: width, dash: dash)
        }
    }

    /// Lines at the ticks of k₁ and k₂.
    private func drawPlaneGrid(level: Float) {
        for axis in 0..<2 {
            let start = model.corners[0]
            let along = model.corners[axis == 0 ? 1 : 3] - start
            let across = model.corners[axis == 0 ? 3 : 1] - start
            for tick in kTicks[axis].values {
                let foot = start + along * Float(tick / model.edgeLengths[axis])
                line(from: projection.place(foot, height: level * model.halfHeight),
                     to: projection.place(foot + across, height: level * model.halfHeight),
                     color: theme.grid, width: 0.75, dash: [])
            }
        }
    }

    // MARK: - Labels

    /// The names, numbers and tick marks around the box.
    private struct Labels {
        var texts: [(text: PlotText, place: CGPoint)] = []
        var ticks: [(start: CGPoint, end: CGPoint, color: NSColor)] = []
        var energyTitle: (text: PlotText, place: CGPoint)?
        var placer = PlotLabelPlacer()

        /// Puts the middle of `text` on `place`, unless it would cover another label.
        @discardableResult
        mutating func add(_ text: PlotText, at place: CGPoint, gap: CGFloat = 3) -> Bool {
            guard placer.take(text.frame(at: place, anchor: BandSurfaceFrame.middle), gap: gap) else { return false }
            texts.append((text, place))
            return true
        }
    }

    /// The area that the box takes together with its labels.
    var bounds: CGRect {
        var bounds = CGRect.null
        for corner in 0..<4 {
            for level: Float in [-1, 1] { bounds = bounds.union(CGRect(origin: place(corner, level), size: .zero)) }
        }
        for (text, place) in labels.texts { bounds = bounds.union(text.frame(at: place, anchor: Self.middle)) }
        if let title = labels.energyTitle {
            let size = CGSize(width: title.text.size.height, height: title.text.size.width)
            let origin = CGPoint(x: title.place.x - size.width / 2, y: title.place.y - size.height / 2)
            bounds = bounds.union(CGRect(origin: origin, size: size))
        }
        return bounds
    }

    func drawLabels() {
        for tick in labels.ticks { line(from: tick.start, to: tick.end, color: tick.color, width: 1, dash: []) }
        for (text, place) in labels.texts { text.draw(at: place, anchor: Self.middle) }
        if let title = labels.energyTitle { title.text.drawUpwards(at: title.place) }
    }

    private func makeLabels() -> Labels {
        var labels = Labels()
        addCornerNames(to: &labels)
        addEnergyAxis(to: &labels)
        // Edge `i` runs from corner `i` to the next one.
        addEdgeAxis(lowest, to: &labels)
        addEdgeAxis((lowest + 3) % 4, to: &labels)
        addBandNames(to: &labels)
        return labels
    }

    /// Each name stands where its corner meets the outline of the box, never on the sheets: the
    /// corner that they hide gets its name at the other end of its vertical edge.
    private func addCornerNames(to labels: inout Labels) {
        let centre = projection.place(SIMD2(0, 0), height: 0)
        for corner in 0..<4 where !model.cornerNames[corner].isEmpty {
            let level: Float = corner == (lowest + 2) % 4 ? 1 : -1
            let place = self.place(corner, level)
            let text = theme.name(model.cornerNames[corner])
            labels.add(text, at: labelCentre(of: text, beside: place, towards: Self.direction(from: centre, to: place), gap: 7))
        }
    }

    private func addEnergyAxis(to labels: inout Labels) {
        let corner = sides.left
        let bottom = place(corner, -1)
        let top = place(corner, 1)
        // Seen from straight above, the axis has no length left.
        guard bottom.y - top.y > 60 else { return }
        var widest: CGFloat = 0
        func add(_ text: PlotText, at energy: Double, color: NSColor) {
            let place = self.place(corner, model.height(of: energy) / model.halfHeight)
            guard labels.add(text, at: CGPoint(x: place.x - 8 - text.size.width / 2, y: place.y), gap: 0) else { return }
            labels.ticks.append((place, CGPoint(x: place.x - 5, y: place.y), color))
            widest = max(widest, text.size.width)
        }
        if let energy = model.fermiEnergy { add(theme.name("E_{F}"), at: energy, color: theme.fermi) }
        for energy in energyTicks.values {
            add(theme.tick(energyTicks.label(energy)), at: energy, color: theme.axis)
        }
        let title = theme.title("E (\(Self.unit("eV", of: energyTicks)))")
        let x = bottom.x - widest - 14 - title.size.height / 2
        labels.energyTitle = (title, CGPoint(x: x, y: (bottom.y + top.y) / 2))
    }

    private func addEdgeAxis(_ edge: Int, to labels: inout Labels) {
        let axis = edge % 2
        // The first two edges run along k₁ and k₂, the others against them.
        let isForward = edge < 2
        let start = place(isForward ? edge : edge + 1, -1)
        let end = place(isForward ? edge + 1 : edge, -1)
        guard hypot(end.x - start.x, end.y - start.y) > 40, model.edgeLengths[axis] > 0 else { return }

        let outwards = outwardNormal(from: start, to: end)
        let ticks = kTicks[axis]
        var reach: CGFloat = 0
        for value in ticks.values {
            let share = CGFloat(value / model.edgeLengths[axis])
            let place = CGPoint(x: start.x + (end.x - start.x) * share, y: start.y + (end.y - start.y) * share)
            let mark = CGPoint(x: place.x + outwards.x * 5, y: place.y + outwards.y * 5)
            let text = theme.tick(ticks.label(value))
            labels.ticks.append((place, mark, theme.axis))
            labels.add(text, at: labelCentre(of: text, beside: mark, towards: outwards, gap: 3))
            reach = max(reach, abs(outwards.x) * text.size.width + abs(outwards.y) * text.size.height)
        }
        // The title lies beyond the numbers, near the middle of the edge or else further along it.
        let title = theme.title("\(axis == 0 ? "k₁" : "k₂") (\(Self.unit(model.unit, of: ticks)))")
        for share in [CGFloat(0.5), 0.35, 0.65, 0.2, 0.8] {
            let place = CGPoint(x: start.x + (end.x - start.x) * share, y: start.y + (end.y - start.y) * share)
            if labels.add(title, at: labelCentre(of: title, beside: place, towards: outwards, gap: reach + 14)) { return }
        }
    }

    private static func unit(_ unit: String, of ticks: PlotTicks) -> String {
        ticks.factor.isEmpty ? unit : "\(ticks.factor) \(unit)"
    }

    /// Names the sheets where they end at the right. Names that would overlap move up.
    private func addBandNames(to labels: inout Labels) {
        let side = model.pointsPerSide
        let index = [0, side - 1, side * side - 1, side * (side - 1)][sides.right]
        let ends = model.sheets.map { (name: $0.name, place: projection.place($0.points[index])) }
        for end in ends.sorted(by: { $0.place.y > $1.place.y }) {
            let text = theme.tick(end.name)
            for step in 0..<4 {
                let place = CGPoint(x: end.place.x + 7 + text.size.width / 2, y: end.place.y - CGFloat(step) * 5)
                if labels.add(text, at: place) { break }
            }
        }
    }

    // MARK: - Geometry

    fileprivate static let middle = CGPoint(x: 0.5, y: 0.5)

    /// The direction away from the box at right angles to one of its lower edges.
    private func outwardNormal(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let along = Self.direction(from: start, to: end)
        let normal = CGPoint(x: -along.y, y: along.x)
        let centre = projection.place(SIMD2(0, 0), height: -model.halfHeight)
        let middle = CGPoint(x: (start.x + end.x) / 2 - centre.x, y: (start.y + end.y) / 2 - centre.y)
        let pointsInwards = normal.x * middle.x + normal.y * middle.y < 0
        // An edge seen from the side leaves both choices; its labels belong below it.
        let pointsUp = abs(middle.x * normal.x + middle.y * normal.y) < 1 && normal.y < 0
        return pointsInwards || pointsUp ? CGPoint(x: -normal.x, y: -normal.y) : normal
    }

    private static func direction(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let length = max(1e-6, hypot(end.x - start.x, end.y - start.y))
        return CGPoint(x: (end.x - start.x) / length, y: (end.y - start.y) / length)
    }

    /// Where the middle of `text` lies when its box ends `gap` before `place`.
    private func labelCentre(of text: PlotText, beside place: CGPoint, towards direction: CGPoint, gap: CGFloat) -> CGPoint {
        let reach = abs(direction.x) * text.size.width / 2 + abs(direction.y) * text.size.height / 2 + gap
        return CGPoint(x: place.x + direction.x * reach, y: place.y + direction.y * reach)
    }

    private func fill(_ corners: [CGPoint]) {
        theme.panel.setFill()
        path(corners).fill()
    }

    private func outline(_ corners: [CGPoint]) {
        theme.axis.setStroke()
        let path = path(corners)
        path.lineWidth = 0.75
        path.stroke()
    }

    private func path(_ corners: [CGPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        path.lineJoinStyle = .round
        for (index, corner) in corners.enumerated() {
            if index == 0 { path.move(to: corner) } else { path.line(to: corner) }
        }
        path.close()
        return path
    }

    private func line(from start: CGPoint, to end: CGPoint, color: NSColor, width: CGFloat, dash: [CGFloat]) {
        PlotLine.draw(from: start, to: end, color: color, width: width, dash: dash)
    }
}
