import AppKit
import MetalKit

/// The single entry point for redrawing the viewport and its derived overlays.
extension MainWindowController {
    func refreshDelegate() {
        if scene.displayMode.is2D {
            canvas.delegate = renderer2D
            renderer2D?.scene = scene
            renderer2D?.selectedKPathNode = selectedRouteNodeIndex
            if let color = renderer?.background { renderer2D?.background = color }
        } else {
            canvas.delegate = renderer
            renderer2D?.scene = scene
            renderer?.selectedKPathNode = selectedRouteNodeIndex
        }
        let is2D = scene.displayMode.is2D
        if lastCoordinationDelegateIs2D != is2D {
            if is2D {
                renderer2D?.coordinationNumbers = installedCoordinationNumbers
                renderer2D?.showCoordinationColors = !installedCoordinationNumbers.isEmpty
                    && state.showCoordinationColors
            }
            lastCoordinationDelegateIs2D = is2D
        }
        // Comparison arrows are runtime-only renderer state; keep the delegate's
        // toggle in step with the sidebar on every delegate refresh.
        renderer?.showDisplacementArrows = state.showComparisonArrows
        installEditorBZCache()
    }

    func setNeedsRender() {
        renderRequestCount += 1
        renderer?.currentCamera = camera
        renderer2D?.currentCamera = camera
        refreshDelegate()
        // Displacement arrows follow the displayed atom ordering (a frame
        // reload may change indices); rebuild them on every render request.
        updateDisplacementArrows()
        updateLabels()
        let text = buildInfoText()
        if infoPanel.string != text { infoPanel.string = text }
        let measured = scene.measurementResult?.summary ?? ""
        if state.measurementSummary != measured { state.measurementSummary = measured }
        // Keep the sidebar Forces readout in sync with the scene's forceSet.
        if state.forceSummary != buildForceSummary() { state.forceSummary = buildForceSummary() }
        // Reflect viewport selection into the atom table (only when changed).
        syncAtomTableSelection()
        canvas.draw()
    }
}
