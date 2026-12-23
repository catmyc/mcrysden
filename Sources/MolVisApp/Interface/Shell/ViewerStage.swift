import AppKit
import SwiftUI

/// The part of a viewer window next to the sidebar: the viewport, which shows the structure or a
/// plot, with bars below it and small panels over it.
final class ViewerStage: NSViewController {
    private let viewport: NSView
    private let bars = NSStackView()
    private var lastOverlay: NSView?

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
        let bar = Self.host(content)
        // A long text is cut off; it must not keep the window wide.
        bar.setContentCompressionResistancePriority(.fittingSizeCompression, for: .horizontal)
        bars.addArrangedSubview(bar)
        bar.widthAnchor.constraint(equalTo: bars.widthAnchor).isActive = true
    }

    /// Puts a panel over the top right of the viewport, below the panels that are already there.
    /// It is as large as its content, so that the mouse still reaches the viewport beside it.
    func addOverlay(_ content: some View) {
        let overlay = Self.host(content)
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

    private static func host(_ content: some View) -> NSView {
        let host = NSHostingView(rootView: content)
        host.sizingOptions = .intrinsicContentSize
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
