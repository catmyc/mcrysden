import AppKit
import SwiftUI

/// The part of a viewer window next to the sidebar: the viewport, which shows the structure or a
/// plot, with bars below it and small panels over it.
final class ViewerStage: NSViewController {
    private let viewport: NSView
    private let bars = NSStackView()
    private var cover: NSView?
    private var lastOverlay: NSView?
    private var dropTarget: NSView?

    init(viewport: NSView) {
        self.viewport = viewport
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ViewerStage is built in code") }

    override func loadView() {
        view = NSView()
        bars.orientation = .vertical
        bars.alignment = .leading
        bars.spacing = 0
        for part in [viewport, bars] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
            part.leadingAnchor.constraint(equalTo: view.leadingAnchor).isActive = true
            part.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
        }
        // The content of the window reaches under the toolbar; the viewport must not.
        NSLayoutConstraint.activate([
            viewport.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            bars.topAnchor.constraint(equalTo: viewport.bottomAnchor),
            bars.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    /// Adds a bar below the ones that are already there.
    func addBar(_ content: some View) {
        let bar = Self.host(content, sizing: .intrinsicContentSize)
        // A long text is cut off; it must not keep the window wide.
        bar.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)
        bars.addArrangedSubview(bar)
        bar.widthAnchor.constraint(equalTo: bars.widthAnchor).isActive = true
    }

    /// Whether the cover lies over the viewport. Otherwise it is not in the window at all: a SwiftUI
    /// view that is only hidden can still take every click and drag from the viewport.
    var isCovered: Bool {
        get { cover?.superview != nil }
        set {
            guard let cover, newValue != isCovered else { return }
            if newValue { spread(cover, inFrontOf: viewport) } else { cover.removeFromSuperview() }
        }
    }

    /// Sets what an empty window shows, and shows it.
    func setCover(_ content: some View) {
        isCovered = false
        cover = Self.host(content, sizing: [])
        isCovered = true
    }

    /// Set while a file that can be opened is dragged over the window.
    var dropTitle: String? {
        didSet {
            guard dropTitle != oldValue else { return }
            dropTarget?.removeFromSuperview()
            dropTarget = dropTitle.map { Self.host(DropTarget(title: $0), sizing: []) }
            if let dropTarget { spread(dropTarget, inFrontOf: nil) }
        }
    }

    /// Lays a view over the whole viewport, right in front of `neighbour` or, without one, of everything.
    private func spread(_ host: NSView, inFrontOf neighbour: NSView?) {
        view.addSubview(host, positioned: .above, relativeTo: neighbour)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: viewport.topAnchor),
            host.bottomAnchor.constraint(equalTo: viewport.bottomAnchor),
            host.leadingAnchor.constraint(equalTo: viewport.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: viewport.trailingAnchor)
        ])
    }

    /// Puts a panel over the top right of the viewport, below the panels that are already there.
    /// It is as large as its content, so that the mouse still reaches the viewport beside it.
    func addOverlay(_ content: some View) {
        let overlay = Self.host(content, sizing: .intrinsicContentSize)
        view.addSubview(overlay)
        let margin: CGFloat = 12
        let top = lastOverlay.map { overlay.topAnchor.constraint(equalTo: $0.bottomAnchor) }
        NSLayoutConstraint.activate([
            top ?? overlay.topAnchor.constraint(equalTo: viewport.topAnchor, constant: margin),
            overlay.trailingAnchor.constraint(equalTo: viewport.trailingAnchor, constant: -margin),
            overlay.leadingAnchor.constraint(greaterThanOrEqualTo: viewport.leadingAnchor, constant: margin)
        ])
        lastOverlay = overlay
    }

    private static func host(_ content: some View, sizing: NSHostingSizingOptions) -> NSView {
        let host = NSHostingView(rootView: content)
        host.sizingOptions = sizing
        host.translatesAutoresizingMaskIntoConstraints = false
        return host
    }
}

extension View {
    /// The background of a panel over the viewport. It hardly lets anything through, because the
    /// scene behind it can have any colour.
    func floatingPanel() -> some View {
        background(Color(nsColor: .windowBackgroundColor).opacity(0.94), in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
    }
}
