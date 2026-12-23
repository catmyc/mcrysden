import AppKit

/// The energies that a plot shows, measured from the energy that its axis calls zero.
struct PlotEnergies: Equatable {
    var window: ClosedRange<Float>?
    /// In eV as calculated.
    var zero: Float = 0
}

/// A plot with the energy on its vertical axis. The band structure and the density of states share
/// the energies, the zero of the axis and the pointer when they stand side by side.
class EnergyPlotView: PlotView {
    /// The energies to show, measured from the zero of the axis. Nil shows all of them.
    final var energyWindow: ClosedRange<Float>? {
        didSet { if energyWindow != oldValue { needsDisplay = true } }
    }
    /// The energy in eV that the axis calls zero.
    final var fermiShift: Float = 0 {
        didSet { if fermiShift != oldValue { needsDisplay = true } }
    }
    final var energies: PlotEnergies {
        get { PlotEnergies(window: energyWindow, zero: fermiShift) }
        set {
            energyWindow = newValue.window
            fermiShift = newValue.zero
        }
    }
    /// The energy under the pointer in the plot beside this one, in eV as calculated.
    final var linkedCursorEnergy: Float? {
        didSet { if linkedCursorEnergy != oldValue { updateCursor() } }
    }
    /// The plot beside this one, which shows the same energies at the same height.
    final weak var neighbour: EnergyPlotView? {
        didSet { needsDisplay = true }
    }

    private let cursorView = PlotCursorView()
    private var pointer: CGPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cursorView.autoresizingMask = [.width, .height]
        cursorView.frame = bounds
        addSubview(cursorView)
    }

    // MARK: - For subclasses

    /// The energies of the data, in eV as calculated.
    var dataEnergies: ClosedRange<Double>? { nil }
    var fermiEnergy: Float? { nil }
    /// The names of the curves. It must not depend on the size of the plot.
    var header: PlotHeader { PlotHeader() }
    /// The room that the axes take from the header.
    var sideMargins: CGFloat { PlotHeader.sideMargins }
    /// The part of the plot between the axes, or nil without data or room for it.
    func makeFrame() -> PlotFrame? { nil }
    /// Tells the owner about the values at the pointer, and returns them as text.
    func pointerMoved(to values: (x: Double, y: Double)?) -> String { "" }

    /// Call it after the data changed.
    final func dataDidChange() {
        needsDisplay = true
        neighbour?.needsDisplay = true
        pointer = nil
        updateCursor()
    }

    // MARK: - Layout

    override final var layoutScale: CGFloat {
        guard neighbour != nil, let superview else { return Self.layoutScale(for: bounds.size) }
        return Self.layoutScale(for: superview.bounds.size)
    }

    /// The shown energies, measured from the zero of the axis.
    final var shownEnergies: ClosedRange<Double>? {
        if let energyWindow, energyWindow.lowerBound.isFinite, energyWindow.upperBound.isFinite,
           energyWindow.lowerBound < energyWindow.upperBound {
            return Double(energyWindow.lowerBound)...Double(energyWindow.upperBound)
        }
        guard let energies = PlotRange.union(dataEnergies, neighbour?.dataEnergies) else { return nil }
        return (energies.lowerBound - shift)...(energies.upperBound - shift)
    }

    private var shift: Double { fermiShift.isFinite ? Double(fermiShift) : 0 }

    /// A calculated energy, measured from the zero of the axis.
    final func shown(_ energy: Float) -> Double { Double(energy) - shift }

    /// Both plots of a pair leave room for the higher header.
    final func headerHeight(theme: PlotTheme) -> CGFloat {
        let own = header.height(for: layoutArea.width - sideMargins, theme: theme)
        guard let neighbour else { return own }
        let width = neighbour.layoutArea.width - neighbour.sideMargins
        return max(own, neighbour.header.height(for: width, theme: theme))
    }

    final func energyAxis(height: CGFloat) -> PlotAxis? {
        guard let shownEnergies else { return nil }
        return PlotAxis(range: shownEnergies, title: energyTitle, unit: "eV", length: height, spacing: 52)
    }

    /// Says what the energies are measured from.
    private var energyTitle: String {
        guard shift != 0 else { return "E" }
        if let fermiEnergy, abs(fermiEnergy - fermiShift) < 0.005 { return "E − E_{F}" }
        return "E \(shift > 0 ? "−" : "+") \(PlotTicks.number(abs(shift), decimals: 2))"
    }

    // MARK: - Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        updateCursor()
    }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        updateCursor()
    }

    /// The values at a point of the view, or nil outside the axes.
    final func values(at point: CGPoint) -> (x: Double, y: Double)? {
        let scale = layoutScale
        guard scale > 0 else { return nil }
        return makeFrame()?.values(at: CGPoint(x: point.x / scale, y: point.y / scale))
    }

    /// Only the view with the lines is drawn again, however many bands lie below it.
    private func updateCursor() {
        let place = pointer.map { CGPoint(x: $0.x / layoutScale, y: $0.y / layoutScale) }
        let frame = pointer == nil && linkedCursorEnergy == nil ? nil : makeFrame()
        let values = place.flatMap { frame?.values(at: $0) }
        let text = pointerMoved(to: values)
        cursorView.show(frame: frame, pointer: values == nil ? nil : place, text: text,
                        level: linkedCursorEnergy.map(shown), theme: theme, scale: layoutScale)
    }
}

/// The lines at the pointer and the values there, over a plot. A view of its own keeps the plot from
/// being drawn again with every move.
final class PlotCursorView: NSView {
    private var frameOfPlot: PlotFrame?
    private var pointer: CGPoint?
    private var text = ""
    private var level: Double?
    private var theme = PlotTheme.light
    private var scale: CGFloat = 1

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(frame: PlotFrame?, pointer: CGPoint?, text: String, level: Double?, theme: PlotTheme, scale: CGFloat) {
        let isEmpty = frame == nil || (pointer == nil && level == nil)
        if isEmpty, frameOfPlot == nil { return }
        frameOfPlot = isEmpty ? nil : frame
        self.pointer = pointer
        self.text = text
        self.level = level
        self.theme = theme
        self.scale = scale
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let frame = frameOfPlot, let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.scaleBy(x: scale, y: scale)
        if let level, pointer == nil, frame.y.range.contains(level) {
            let y = frame.vertical(level)
            line(from: CGPoint(x: frame.rect.minX, y: y), to: CGPoint(x: frame.rect.maxX, y: y))
        }
        if let pointer { drawPointer(pointer, in: frame.rect) }
        context.restoreGState()
    }

    private func drawPointer(_ pointer: CGPoint, in rect: CGRect) {
        line(from: CGPoint(x: rect.minX, y: pointer.y), to: CGPoint(x: rect.maxX, y: pointer.y))
        line(from: CGPoint(x: pointer.x, y: rect.minY), to: CGPoint(x: pointer.x, y: rect.maxY))
        guard !text.isEmpty else { return }
        let label = theme.title(text)
        let size = CGSize(width: label.size.width + 12, height: label.size.height + 6)
        // Beside the pointer, on the side where there is room.
        let x = pointer.x + 10 + size.width <= rect.maxX ? pointer.x + 10 : max(rect.minX, pointer.x - 10 - size.width)
        let y = pointer.y - 10 - size.height >= rect.minY ? pointer.y - 10 - size.height : pointer.y + 10
        let plate = CGRect(origin: CGPoint(x: x, y: y), size: size)
        (theme.background ?? .white).setFill()
        NSBezierPath(roundedRect: plate, xRadius: 4, yRadius: 4).fill()
        theme.axis.setStroke()
        let border = NSBezierPath(roundedRect: plate.insetBy(dx: 0.25, dy: 0.25), xRadius: 4, yRadius: 4)
        border.lineWidth = 0.5
        border.stroke()
        label.draw(at: CGPoint(x: plate.minX + 6, y: plate.midY), anchor: CGPoint(x: 0, y: 0.5))
    }

    private func line(from start: CGPoint, to end: CGPoint) {
        PlotLine.draw(from: start, to: end, color: theme.quietInk, width: 0.75, dash: [2, 2])
    }
}
