import AppKit

/// The band structure and the density of states: side by side with the same energies at the same
/// height when there are both, otherwise the one that there is.
final class LinkedGraphsView: NSView {
    let bandView: BandGrapherView
    let dosView: DOSGrapherView

    var bandPresent: Bool {
        didSet { if bandPresent != oldValue { arrange() } }
    }
    var dosPresent: Bool {
        didSet { if dosPresent != oldValue { arrange() } }
    }

    var exportBackground: NSColor? {
        didSet { for plot in plots { plot.exportBackground = exportBackground } }
    }
    var isExportTransparent = false {
        didSet { for plot in plots { plot.isExportTransparent = isExportTransparent } }
    }

    var energies: PlotEnergies {
        get { bandView.energies }
        set { for plot in plots { plot.energies = newValue } }
    }

    private var plots: [EnergyPlotView] { [bandView, dosView] }

    override var isFlipped: Bool { true }

    init(frame: NSRect, bandView: BandGrapherView, dosView: DOSGrapherView,
         band: BandStructure?, dos: DensityOfStates?, bandPresent: Bool, dosPresent: Bool) {
        self.bandView = bandView
        self.dosView = dosView
        self.bandPresent = bandPresent
        self.dosPresent = dosPresent
        super.init(frame: frame)
        bandView.bandStructure = band
        dosView.densityOfStates = dos
        addSubview(bandView)
        addSubview(dosView)
        arrange()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Plots are built in code") }

    /// The band structure gets the wider part, because it also carries the energy labels.
    private func arrange() {
        let isPair = bandPresent && dosPresent
        bandView.isHidden = !bandPresent
        dosView.isHidden = !dosPresent
        bandView.neighbour = isPair ? dosView : nil
        dosView.neighbour = isPair ? bandView : nil
        let split = isPair ? (bounds.width * 0.6).rounded() : (bandPresent ? bounds.width : 0)
        bandView.frame = NSRect(x: 0, y: 0, width: split, height: bounds.height)
        dosView.frame = NSRect(x: split, y: 0, width: bounds.width - split, height: bounds.height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        arrange()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { arrange() }

    /// In a window the two plots draw themselves. An export only asks the container.
    override func draw(_ dirtyRect: NSRect) {
        guard window == nil, let context = NSGraphicsContext.current?.cgContext else { return }
        for plot in plots where !plot.isHidden && plot.bounds.width >= 1 && plot.bounds.height >= 1 {
            context.saveGState()
            context.translateBy(x: plot.frame.minX, y: plot.frame.minY)
            plot.draw(plot.bounds)
            context.restoreGState()
        }
    }
}
