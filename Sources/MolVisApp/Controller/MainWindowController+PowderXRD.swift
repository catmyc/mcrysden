import AppKit
import simd
import UniformTypeIdentifiers

/// Everything a powder pattern is calculated from.
struct PowderXRDInputs: Equatable {
    var cell: Cell?
    var atoms: [Atom]
    var periodicDim: Int
    var symmetryOperations: [CrystalSymmetryOperation]?
    /// Measured or calculated density to use instead of atomic form factors.
    var electronDensity: FieldSamples?
    var wavelength: Float
    var maxTwoTheta: Float
    var peakWidth: Float

    /// True if only the settings of the measurement differ.
    func hasSameStructure(as other: PowderXRDInputs) -> Bool {
        cell == other.cell && atoms == other.atoms && periodicDim == other.periodicDim
            && symmetryOperations == other.symmetryOperations && electronDensity == other.electronDensity
    }

    func calculatePattern() -> XRDPattern {
        PowderXRD.analyze(cell: cell, atoms: atoms, periodicDim: periodicDim, wavelength: wavelength,
                          maxTwoTheta: maxTwoTheta, fwhm: peakWidth, symmetryOps: symmetryOperations,
                          electronDensity: electronDensity?.field)
    }
}

/// Powder diffraction window, computation and export.
extension MainWindowController {
    /// Lazily create (once) and show the auxiliary Powder XRD window.
    func showPowderXRD() {
        if xrdWindow == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                backing: .buffered, defer: false)
            win.title = "Powder XRD"
            win.isReleasedWhenClosed = false
            win.contentView = xrdGrapher
            xrdWindow = win
        }
        xrdWindow?.makeKeyAndOrderFront(nil)
        updatePowderXRD()
    }

    /// Keeps the powder pattern in step with the structure and the settings.
    ///
    /// The calculation can take seconds. It runs in the background once the user has stopped
    /// changing things, and only while its window is open. A pattern of another structure is
    /// removed at once, so that it cannot be read or exported by mistake.
    func updatePowderXRD() {
        if xrdGrapher.showLabels != state.xrdShowLabels { xrdGrapher.showLabels = state.xrdShowLabels }
        let inputs = scene.isCrystal ? powderXRDInputs() : nil
        guard inputs != live.xrdInputs || (inputs != nil && !live.xrd.isRunning && state.xrdPattern == nil) else { return }
        live.xrd.cancel()
        let isOpen = xrdWindow?.isVisible == true
        if let inputs, let previous = live.xrdInputs, isOpen, inputs.hasSameStructure(as: previous) {
            // Only the settings changed. The old curve stays until the new one is ready.
        } else {
            installPowderXRD(nil)
        }
        live.xrdInputs = isOpen ? inputs : nil
        guard let inputs, isOpen else { return }
        state.show("Calculating…", in: \.xrdStatusText)
        live.xrd.start(after: 0.2, work: { _ in inputs.calculatePattern() }, deliver: { [weak self] pattern in
            self?.installPowderXRD(pattern)
        })
    }

    private func powderXRDInputs() -> PowderXRDInputs {
        let choice = max(0, min(state.xrdWavelengthIndex, PowderXRD.wavelengthOptions.count - 1))
        return PowderXRDInputs(
            cell: scene.cell,
            atoms: scene.baseAtoms.isEmpty ? scene.atoms : scene.baseAtoms,
            periodicDim: scene.periodicDim,
            symmetryOperations: scene.crystalSymmetry?.symmetry?.symmetryOperations,
            electronDensity: state.xrdUseElectronDensity ? scene.scalarField.map(FieldSamples.init) : nil,
            wavelength: PowderXRD.wavelengthOptions[choice].wavelength,
            maxTwoTheta: state.xrdMaxTwoTheta,
            peakWidth: state.xrdFWHM)
    }

    /// Shows a pattern and describes it in the sidebar, or removes the one that is shown.
    func installPowderXRD(_ pattern: XRDPattern?) {
        if state.xrdPattern != nil || pattern != nil {
            state.xrdPattern = pattern
            xrdGrapher.pattern = pattern
        }
        state.show(pattern.map(Self.describe) ?? "", in: \.xrdStatusText)
    }

    private static func describe(_ pattern: XRDPattern) -> String {
        guard pattern.isAvailable else { return pattern.unavailableReason ?? "unavailable" }
        var text = "\(pattern.peaks.count) peaks · source: \(pattern.sourceDescription)"
        if let strongest = pattern.peaks.max(by: { $0.relativeIntensity < $1.relativeIntensity }),
           let label = strongest.hklLabels.first {
            text += " · strongest \(label) at 2θ = \(String(format: "%.2f", strongest.twoTheta))°"
        }
        return text
    }

    func exportPowderXRDCSV() {
        guard let pattern = state.xrdPattern else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "xrd-pattern.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                try pattern.peaksCSV().write(to: url, atomically: true, encoding: .utf8)
            } catch {
                self.presentExportError(error, title: "XRD CSV export failed")
            }
        }
    }
}
