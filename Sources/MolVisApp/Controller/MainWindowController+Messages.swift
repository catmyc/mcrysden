import AppKit

/// Tells the user what went wrong, and copies details for use elsewhere.
extension MainWindowController {
    /// Shows why an action failed. A window that is hidden or in the Dock cannot show a sheet, so
    /// the reason waits there as a notice.
    func presentError(_ error: Error, title: String) {
        let reason = ErrorText.reason(error)
        Console.error("\(title). \(reason)")
        guard window.isVisible else {
            shell.model.show(Notice(subject: .failure, symbol: "exclamationmark.triangle.fill",
                                    text: "\(title). \(reason)"))
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = reason
        alert.beginSheetModal(for: window)
    }

    /// Says what is missing in the view: atoms that the file leaves out, or the bonds.
    func showSceneMessages() {
        show(scene.notices.joined(separator: " "), on: .file)
        show(scene.bondProblem ?? "", on: .bonds)
    }

    private func show(_ text: String, on subject: Notice.Subject) {
        guard !text.isEmpty else { return shell.model.dismissNotice(on: subject) }
        shell.model.show(Notice(subject: subject, symbol: "exclamationmark.triangle.fill", text: text))
    }

    /// Copies the values of all selected atoms, also of those the panel leaves out.
    func copySelection() {
        let readout = SelectionReadout(scene, analysis: state.coordinationEnabled ? coordinationAnalysis : nil,
                                       coordinationNumbers: installedCoordinationNumbers, atomLimit: .max)
        guard let readout else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(readout.text, forType: .string)
        confirm("Copied the selected atoms as a table.")
    }

    /// Says for a moment that a command without visible effect has worked.
    func confirm(_ text: String) {
        shell.model.show(Notice(subject: .success, symbol: "checkmark.circle.fill", text: text, lifetime: 2.5))
    }

    /// Goes back one step: a finished measurement starts again, picked atoms are dropped, and a
    /// measuring mode without picks ends. Returns false if there is nothing to go back from.
    @discardableResult
    func clearSelection() -> Bool {
        if !scene.selectedAtoms.isEmpty || scene.measurementResult != nil {
            scene.selectedAtoms = []
            scene.measurementResult = nil
            setNeedsRender()
            return true
        }
        guard state.measurementMode != .none else { return false }
        beginMeasurementMode(.none)
        return true
    }
}
