import AppKit

enum PlotExportError: Error, LocalizedError {
    case noImage

    var errorDescription: String? { "The plot could not be drawn into an image" }
}

/// Base class of the plots. One drawing path serves the window, image files, PDF and paper, so that
/// every export shows the picture of the window.
class PlotView: NSView {
    /// The background of an export. Without one it is white.
    var exportBackground: NSColor? {
        didSet { needsDisplay = true }
    }
    /// Leaves the background out of an export.
    var isExportTransparent = false {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Plots are built in code") }

    /// A view without a window is drawn for a file or for paper.
    final var isExporting: Bool { window == nil || exportBackground != nil || isExportTransparent }

    final var theme: PlotTheme {
        guard isExporting else { return .onScreen(effectiveAppearance) }
        if let exportBackground { return .suited(to: exportBackground) }
        var theme = PlotTheme.light
        if isExportTransparent { theme.background = nil }
        return theme
    }

    /// Text and lines grow with the plot. A figure for a paper is therefore as easy to read as the
    /// window, whatever its number of pixels.
    static func layoutScale(for size: CGSize) -> CGFloat {
        let fit = min(size.width / 720, size.height / 540)
        return max(fit, min(0.9, fit * 1.8))
    }

    var layoutScale: CGFloat { Self.layoutScale(for: bounds.size) }

    /// The area to draw in, in units of the layout.
    final var layoutArea: CGRect {
        let scale = layoutScale
        return CGRect(x: 0, y: 0, width: bounds.width / scale, height: bounds.height / scale)
    }

    final override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, bounds.width >= 1, bounds.height >= 1 else { return }
        let theme = self.theme
        if let background = theme.background {
            background.setFill()
            bounds.fill()
        }
        context.saveGState()
        context.scaleBy(x: layoutScale, y: layoutScale)
        drawPlot(in: layoutArea, theme: theme, context: context)
        context.restoreGState()
    }

    /// Draws everything on top of the background. Subclasses override it.
    func drawPlot(in area: CGRect, theme: PlotTheme, context: CGContext) {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    /// Says in the middle of the plot why there is nothing else to see.
    final func drawMessage(_ message: String, in area: CGRect, theme: PlotTheme) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let text = NSAttributedString(string: message, attributes: [
            .font: theme.titleFont, .foregroundColor: theme.quietInk, .paragraphStyle: style
        ])
        let width = max(1, min(420, area.width - 32))
        let height = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                       options: .usesLineFragmentOrigin).height
        text.draw(with: CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height),
                  options: .usesLineFragmentOrigin)
    }
}
