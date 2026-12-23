import AppKit
import simd

/// Keeps the labels over the canvas up to date.
extension MainWindowController {
    /// Places the labels of atoms, bonds, the scale and the k-path for the live viewport.
    func updateLabels() {
        if !state.editKPathOnBZ {
            reciprocalHoverCandidate = nil
            reciprocalHoverCursor = nil
        }
        var labels: [LabelOverlayView.Label] = []
        let camera = renderCamera()
        if let viewport = labelViewport(for: canvas.bounds.size), (try? Camera.validated(camera)) != nil {
            labels = persistentLabels(viewport: viewport, camera: camera)
            if let tooltip = reciprocalTooltipLabel() { labels.append(tooltip) }
        } else {
            reciprocalHoverCandidate = nil
            reciprocalHoverCursor = nil
            canvas.invalidateReciprocalAccessibilityFocus()
        }
        // An assignment draws all of them again.
        if labelOverlay.labels != labels { labelOverlay.labels = labels }
    }

    /// The labels of the scene without the tooltip, for a view of the given size. An export may have
    /// another shape than the canvas.
    func persistentLabels(viewport: SIMD2<Float>, camera: Camera) -> [LabelOverlayView.Label] {
        guard !canvas.isHidden else { return [] }
        var labels = SceneLabels(scene: scene)
        if scene.isCrystal, scene.showBrillouinZone, !scene.kPathPoints.isEmpty,
           let zone = editorLandmarks().presentation, validBZPresentation(zone) {
            labels.zone = zone
            labels.selectedPoint = selectedRouteNodeIndex ?? renderer?.selectedKPathNode
        }
        return labels.place(for: camera, in: viewport, cache: &live.labels)
    }

    func labelViewport(for size: CGSize) -> SIMD2<Float>? {
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0,
              size.width <= CGFloat(Float.greatestFiniteMagnitude),
              size.height <= CGFloat(Float.greatestFiniteMagnitude) else { return nil }
        let width = Float(size.width)
        let height = Float(size.height)
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        return SIMD2<Float>(width, height)
    }
}
