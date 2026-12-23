import AppKit

/// Redrawing the viewport and everything around it that shows the scene.
extension MainWindowController {
    /// Asks for a new picture. It is drawn once at the next refresh of the display, however often
    /// this is called until then. Exports, copies and prints do not depend on it: they draw the
    /// scene themselves.
    func setNeedsRender() {
        prepareRenderer()
        guard window.isVisible else {
            // Nothing is on screen. AppKit draws the canvas when the window appears.
            updateOverlays()
            canvas.needsDisplay = true
            return
        }
        requestRedraw()
    }

    private func requestRedraw() {
        live.redraw.request(in: window) { [weak self] in self?.redrawNow() }
    }

    /// Hands over what the renderer needs besides the scene.
    func prepareRenderer() {
        renderer?.currentCamera = camera
        renderer?.selectedKPathNode = selectedRouteNodeIndex
        renderer?.showDisplacementArrows = state.showComparisonArrows
    }

    private func redrawNow() {
        // With two pictures waiting for the GPU, another one would block the main thread until the
        // first is done. Try again at the next refresh, and leave the time to the user's input.
        if let renderer, renderer.picturesInFlight >= 2 { return requestRedraw() }
        updateOverlays()
        if !canvas.isHidden { canvas.draw() }
    }

    /// Brings the labels, the arrows and the text about the scene up to date.
    private func updateOverlays() {
        updateDisplacementArrows()
        updateLabels()
        refreshShell()
        showBondProblem()
        state.show(scene.measurementResult?.summary ?? "", in: \.measurementSummary)
        state.show(buildForceSummary(), in: \.forceSummary)
        syncAtomTableSelection()
    }

    /// Says over the viewport why a structure is shown without bonds.
    private func showBondProblem() {
        guard live.bondProblem != scene.bondProblem else { return }
        live.bondProblem = scene.bondProblem
        if let problem = scene.bondProblem {
            shell.model.show(Notice(subject: .bonds, symbol: "exclamationmark.triangle.fill", text: problem))
        } else {
            shell.model.dismissNotice(on: .bonds)
        }
    }
}
