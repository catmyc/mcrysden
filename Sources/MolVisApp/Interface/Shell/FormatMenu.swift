import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A file format that an export panel offers.
protocol ExportFormat: CaseIterable, Equatable {
    var label: String { get }
    var fileExtension: String { get }
}

extension StructureExportFormat: ExportFormat {}

enum ImageFormat: String, ExportFormat {
    case png, pdf, svg, eps, ps

    var label: String {
        switch self {
        case .png: return "PNG image"
        case .pdf: return "PDF document"
        case .svg: return "SVG drawing"
        case .eps: return "Encapsulated PostScript (EPS)"
        case .ps: return "PostScript (PS)"
        }
    }

    var fileExtension: String { rawValue }
}

/// The choice of a format below a save panel. The panel puts the extension behind the file name.
final class FormatMenu<Format: ExportFormat>: NSObject {
    private let formats = Array(Format.allCases)
    private let menu = NSPopUpButton()
    private weak var panel: NSSavePanel?

    var format: Format { formats[max(0, menu.indexOfSelectedItem)] }

    /// Shows the menu in `panel`, with `options` below it. Whoever runs the panel keeps this object.
    init(in panel: NSSavePanel, selecting format: Format, options: NSView? = nil) {
        self.panel = panel
        super.init()
        for format in formats { menu.menu?.addItem(withTitle: format.label, action: nil, keyEquivalent: "") }
        menu.selectItem(at: formats.firstIndex(of: format) ?? 0)
        menu.target = self
        menu.action = #selector(formatChanged)
        let row = NSStackView(views: [NSTextField(labelWithString: "Format:"), menu])
        let column = NSStackView(views: [row] + (options.map { [$0] } ?? []))
        column.orientation = .vertical
        column.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
        column.frame.size = column.fittingSize
        panel.accessoryView = column
        formatChanged()
    }

    @objc private func formatChanged() {
        panel?.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .data]
    }
}
