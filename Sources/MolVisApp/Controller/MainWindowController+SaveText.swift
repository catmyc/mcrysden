import AppKit
import UniformTypeIdentifiers

/// Saves results of an analysis as text.
extension MainWindowController {
    /// Asks where to save `text`, and tells the user if it cannot be written.
    func saveText(_ text: String, named name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [name.hasSuffix(".csv") ? .commaSeparatedText : .plainText]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                // Writing onto the open file would destroy it.
                try App.validateGUIWriteDestination(url, source: self.sourceURL)
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                self.presentError(error, title: "\(url.lastPathComponent) could not be saved")
            }
        }
    }
}
