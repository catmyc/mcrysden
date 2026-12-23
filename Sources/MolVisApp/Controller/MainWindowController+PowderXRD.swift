import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Powder diffraction window, computation and export.
extension MainWindowController {
    // MARK: - Powder XRD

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
        xrdGrapher.pattern = state.xrdPattern
        xrdGrapher.showLabels = state.xrdShowLabels
        updatePowderXRD()       // skips its work while the window is hidden
    }

    /// Recompute the powder XRD pattern for the current scene and settings.
    /// PowderXRD.analyze is O(hklLimit³ · atoms · symmetryOps) and can block
    /// the main thread for seconds on large cells, so it is debounced (~0.2 s)
    /// and computed on a global queue; a generation token discards stale
    /// completions. The non-crystal clear path stays synchronous.
    func updatePowderXRD() {
        guard scene.isCrystal else {
            state.xrdPattern = nil
            state.xrdStatusText = ""
            cancelXRDRequest()
            return
        }
        // When the XRD panel is not visible, skip the expensive compute
        // entirely — the grapher only reads when visible and the CSV export
        // is triggered from the panel. The previous pattern is left in place.
        guard xrdWindow?.isVisible == true else { return }

        // Cancel any pending debounce + work from a prior call.
        cancelXRDRequest()
        xrdGeneration += 1
        let generation = xrdGeneration

        // Snapshot ALL inputs on the main thread before the debounce fires so
        // the background closure never touches mutable controller state.
        let cell = scene.cell
        let atoms = scene.baseAtoms.isEmpty ? scene.atoms : scene.baseAtoms
        let periodicDim = scene.periodicDim
        let wavelengthIndex = max(0, min(state.xrdWavelengthIndex, PowderXRD.wavelengthOptions.count - 1))
        let wavelength = PowderXRD.wavelengthOptions[wavelengthIndex].wavelength
        let maxTwoTheta = state.xrdMaxTwoTheta
        let fwhm = state.xrdFWHM
        let symmetryOps = state.crystalSymmetry?.symmetry?.symmetryOperations
        let electronDensity = state.xrdUseElectronDensity ? scene.scalarField : nil
        let showLabels = state.xrdShowLabels
        let token = CoordinationCancellationToken()
        xrdCancellationToken = token

        let work = DispatchWorkItem {
            guard !token.isCancelled() else { return }
            let result = PowderXRD.analyze(
                cell: cell,
                atoms: atoms,
                periodicDim: periodicDim,
                wavelength: wavelength,
                maxTwoTheta: maxTwoTheta,
                hklLimit: 8,
                fwhm: fwhm,
                curveStep: 0.05,
                symmetryOps: symmetryOps,
                electronDensity: electronDensity
            )
            guard !token.isCancelled() else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !token.isCancelled(), self.xrdGeneration == generation,
                      self.xrdCancellationToken === token else { return }
                self.installPowderXRD(result: result, showLabels: showLabels)
                self.xrdWorkItem = nil
                self.xrdCancellationToken = nil
            }
        }
        xrdWorkItem = work
        xrdDebounceCancellation = coordinationDebounceScheduler(0.20) {
            DispatchQueue.global(qos: .userInitiated).async(execute: work)
        }
    }

    /// Cancel any pending XRD debounce + background work.
    func cancelXRDRequest() {
        xrdCancellationToken?.cancel()
        xrdCancellationToken = nil
        xrdWorkItem?.cancel()
        xrdWorkItem = nil
        xrdDebounceCancellation?()
        xrdDebounceCancellation = nil
    }

    /// Publish a computed XRD pattern to state + the live grapher. Always
    /// called on the main thread after the generation token confirms currency.
    func installPowderXRD(result: XRDPattern, showLabels: Bool) {
        state.xrdPattern = result
        if result.isAvailable {
            var text = "\(result.peaks.count) peaks · source: \(result.sourceDescription)"
            if let strongest = result.peaks.max(by: { $0.relativeIntensity < $1.relativeIntensity }),
               let label = strongest.hklLabels.first {
                text += " · strongest \(label) at 2θ = \(String(format: "%.2f", strongest.twoTheta))°"
            }
            state.xrdStatusText = text
        } else {
            state.xrdStatusText = result.unavailableReason ?? "unavailable"
        }
        if let window = xrdWindow, window.isVisible {
            xrdGrapher.pattern = result
            xrdGrapher.showLabels = showLabels
        }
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
                print("[mcrysden] XRD CSV export failed: \(error)")
                self.presentExportError(error, title: "XRD CSV export failed")
            }
        }
    }
}
