import AppKit

/// The panel of File > Open. A file of an unknown kind is dimmed, until the user chooses the
/// format to read it as.
final class OpenPanel: NSObject, NSOpenSavePanelDelegate {
    private let panel = NSOpenPanel()
    private let formats = NSPopUpButton()

    /// Asks for files and passes them to `open`. The panel is a sheet if `window` can show one.
    static func show(on window: NSWindow?, open: @escaping ([URL], ParseFormat?) -> Void) {
        let picker = OpenPanel()
        // The panel does not own its delegate, so this closure keeps it for as long as it is open.
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK { open(picker.panel.urls, picker.format) }
        }
        if let window, window.isVisible, !window.isMiniaturized {
            picker.panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            picker.panel.begin(completionHandler: finish)
        }
    }

    private override init() {
        super.init()
        panel.allowsMultipleSelection = true
        panel.delegate = self
        panel.accessoryView = makeAccessory()
        panel.isAccessoryViewDisclosed = true
    }

    /// nil while the file name and the content decide.
    private var format: ParseFormat? {
        let index = formats.indexOfSelectedItem - 1
        return App.formatTable.indices.contains(index) ? App.formatTable[index].format : nil
    }

    private func makeAccessory() -> NSView {
        formats.addItem(withTitle: "Automatic")
        // Not `addItems`, which would drop a title that occurs twice and shift the indices.
        for info in App.formatTable { formats.menu?.addItem(withTitle: info.name, action: nil, keyEquivalent: "") }
        formats.target = self
        formats.action = #selector(formatChanged)
        let row = NSStackView(views: [NSTextField(labelWithString: "Read as:"), formats])
        row.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        return row
    }

    @objc private func formatChanged() { panel.validateVisibleColumns() }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.hasDirectoryPath || format != nil || App.canOpen(url)
    }
}
