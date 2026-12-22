import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Brillouin-zone k-path editor: picking, hover, accessibility, framing.
extension MainWindowController {
    // MARK: - World protocol

    var isReciprocalPathEditing: Bool {
        state.editKPathOnBZ && scene.isCrystal
    }

    func reciprocalViewportSizeDidChange(_ viewport: SIMD2<Float>) {
        guard validReciprocalViewport(viewport) else {
            return
        }
        guard isReciprocalPathEditing else {
            setNeedsRender()
            return
        }
        // A resize can briefly produce an aspect ratio that cannot fit inside the
        // fixed depth range. Keep the established editor camera and defer the fit;
        // entry/projection failures still use their rejecting paths below.
        clearReciprocalHover()
        canvas.invalidateReciprocalAccessibilityFocus()
        _ = frameReciprocalEditor(viewport: viewport)
        setNeedsRender()
    }

    /// Project one BZ candidate exactly as the mouse picker does. Accessibility
    /// and keyboard descriptors use this seam so offscreen, clipped, or behind
    /// landmarks cannot become actions that are not actually visible.
    static func projectVisibleBZCandidate(
        _ candidate: BZCandidate,
        presentation: BZPresentation,
        camera: Camera,
        viewport: SIMD2<Float>
    ) -> (point: SIMD2<Float>, depth: Float, screenRadius: Float)? {
        guard viewport.x > 0, viewport.y > 0,
              viewport.x.isFinite, viewport.y.isFinite,
              (try? Camera.validated(camera)) != nil,
              candidate.point.frac.x.isFinite,
              candidate.point.frac.y.isFinite,
              candidate.point.frac.z.isFinite,
              candidate.cartesian.x.isFinite,
              candidate.cartesian.y.isFinite,
              candidate.cartesian.z.isFinite else { return nil }
        let aspect = viewport.x / viewport.y
        guard aspect.isFinite, aspect > 0 else { return nil }
        let view = camera.viewMatrix()
        let projection = camera.projectionMatrix(aspect: aspect)
        func project(_ world: SIMD3<Float>, requireVisible: Bool) -> (point: SIMD2<Float>, depth: Float)? {
            guard world.x.isFinite, world.y.isFinite, world.z.isFinite else { return nil }
            let viewPosition = view * SIMD4<Float>(world.x, world.y, world.z, 1)
            let depth = -viewPosition.z
            guard depth > 0.01, depth.isFinite else { return nil }
            let clip = projection * viewPosition
            guard clip.x.isFinite, clip.y.isFinite, clip.z.isFinite, clip.w.isFinite,
                  clip.w > 1e-10 else { return nil }
            let ndc = clip / clip.w
            guard ndc.x.isFinite, ndc.y.isFinite, ndc.z.isFinite else { return nil }
            if requireVisible {
                guard ndc.x >= -1, ndc.x <= 1,
                      ndc.y >= -1, ndc.y <= 1,
                      ndc.z >= 0, ndc.z <= 1 else { return nil }
            }
            let point = SIMD2<Float>((ndc.x * 0.5 + 0.5) * viewport.x,
                                     (1 - (ndc.y * 0.5 + 0.5)) * viewport.y)
            guard point.x.isFinite, point.y.isFinite else { return nil }
            return (point, depth)
        }

        let world = presentation.world(cartesian: candidate.cartesian)
        guard let projectedCenter = project(world, requireVisible: true) else { return nil }
        let half = presentation.landmarkHalfExtent
        guard half.isFinite, half > 0 else { return nil }

        // Use the exact six endpoints emitted by Renderer.crossLineSegments. A
        // clipped endpoint contributes no unbounded radius; the final cap keeps
        // malformed perspective geometry from turning the whole canvas clickable.
        var maximumRadius: Float = 0
        for endpoint in Renderer.crossLineSegments(world, half: half) {
            guard let projectedEndpoint = project(endpoint, requireVisible: false) else { continue }
            let delta = projectedEndpoint.point - projectedCenter.point
            let radius = sqrt(delta.x * delta.x + delta.y * delta.y)
            guard radius.isFinite else { continue }
            maximumRadius = max(maximumRadius, radius)
        }
        let minimumRadius = BZPresentation.landmarkPickMinimumRadius
        let viewportRadius = max(viewport.x, viewport.y)
        let safeCap = max(minimumRadius,
                          min(BZPresentation.landmarkScreenRadiusCap, viewportRadius))
        let screenRadius = min(safeCap, max(minimumRadius, maximumRadius))
        guard screenRadius.isFinite, screenRadius > 0 else { return nil }
        return (projectedCenter.point, projectedCenter.depth, screenRadius)
    }

    /// Project BZ-candidate world positions with the effective render camera and
    /// pick the nearest *visible* candidate to `click`. Primary ordering is screen-space
    /// distance (closest to the pointer wins); depth is only a tie-break for markers that
    /// overlap on screen. Returns nil on a miss or any invalid input — never traps.
    /// `click` and `viewport` are in top-origin pixels.
    static func pickBZCandidate(
        candidates: [BZCandidate],
        presentation: BZPresentation,
        camera: Camera,
        viewport: SIMD2<Float>,
        click: SIMD2<Float>,
        radiusPx: Float? = nil
    ) -> BZCandidate? {
        // Validate the query before doing any work: a positive finite radius, a positive
        // finite viewport, and a finite click that actually falls inside the viewport.
        if let radiusPx {
            guard radiusPx > 0, radiusPx.isFinite else { return nil }
        }
        guard viewport.x > 0, viewport.y > 0,
              viewport.x.isFinite, viewport.y.isFinite,
              click.x.isFinite, click.y.isFinite,
              click.x >= 0, click.x <= viewport.x,
              click.y >= 0, click.y <= viewport.y else { return nil }
        var best: BZCandidate?
        var bestDist = Float.infinity        // best screen-space distance squared
        var bestDepth = Float.infinity       // tie-break: nearest (smallest view -z)
        for cand in candidates {
            guard let projected = projectVisibleBZCandidate(cand, presentation: presentation,
                                                             camera: camera, viewport: viewport) else { continue }
            let hitRadius = radiusPx ?? projected.screenRadius
            guard hitRadius.isFinite, hitRadius > 0 else { continue }
            let radiusSq = hitRadius * hitRadius
            guard radiusSq.isFinite else { continue }
            let dx = projected.point.x - click.x, dy = projected.point.y - click.y
            let dist = dx * dx + dy * dy
            guard dist <= radiusSq else { continue }
            // Closer on screen wins; an actual/near screen-distance tie goes to depth.
            if dist < bestDist - 1e-3 || (dist <= bestDist + 1e-3 && projected.depth < bestDepth) {
                bestDist = dist; bestDepth = projected.depth; best = cand
            }
        }
        return best
    }

    /// Returns the editor's cached BZ candidates plus a BZPresentation, building the BZ at
    /// most once per `bzEpoch` (and caching a failed build as nil candidates). A fresh or
    /// invalidated cache builds lazily on first use; repeated clicks within the same
    /// loaded/frame scene reuse the result. Returns nil presentation when there is no cell
    /// or the build failed.
    func editorLandmarks() -> (candidates: [BZCandidate], presentation: BZPresentation?) {
        if bzEditCache.epoch != bzEpoch {
            bzEditCache.epoch = bzEpoch
            if let cell = scene.cell {
                let bz = BrillouinZone.build(cell: cell, atoms: scene.baseAtoms)
                bzEditCache.bz = bz
                bzEditCache.candidates = bz?.candidates() ?? []
            } else {
                bzEditCache.bz = nil
                bzEditCache.candidates = []
            }
            bzBuildCount += 1
        }
        installEditorBZCache()
        guard let bz = bzEditCache.bz else { return (bzEditCache.candidates, nil) }
        return (bzEditCache.candidates, BZPresentation(bz: bz, scene: scene))
    }

    /// Keep both live renderer implementations on the same controller-built
    /// positive or negative BZ cache. Standalone renderers still build lazily.
    func installEditorBZCache() {
        guard bzEditCache.epoch == bzEpoch else { return }
        renderer?.installBrillouinZoneCache(bz: bzEditCache.bz,
                                            candidates: bzEditCache.candidates)
        renderer2D?.installBrillouinZoneCache(bz: bzEditCache.bz,
                                              candidates: bzEditCache.candidates)
    }

    static let maximumReciprocalAccessibilityChildren = 4096

    static func reciprocalCandidateTypeName(_ type: BZPointType) -> String {
        switch type {
        case .center: return "Gamma point"
        case .edge: return "BZ vertex"
        case .line: return "BZ edge midpoint"
        case .polyface: return "BZ face center"
        }
    }

    static func reciprocalFractionDescription(_ frac: SIMD3<Float>) -> String {
        String(format: "(%.4f, %.4f, %.4f)", frac.x, frac.y, frac.z)
    }

    /// Return only the landmarks that are actually drawable in the current
    /// editor viewport. The BZ and candidate array come from editorLandmarks(),
    /// so AX queries and keyboard cycling never rebuild the BZ.
    func reciprocalAccessibilityDescriptors(viewport: SIMD2<Float>)
        -> [ReciprocalAccessibilityDescriptor] {
        guard isReciprocalPathEditing,
              !canvas.isHidden,
              validReciprocalViewport(viewport) else { return [] }
        let (candidates, presentation) = editorLandmarks()
        guard let presentation, validBZPresentation(presentation) else { return [] }
        let camera = renderCamera()
        var descriptors: [ReciprocalAccessibilityDescriptor] = []
        descriptors.reserveCapacity(min(candidates.count, Self.maximumReciprocalAccessibilityChildren))
        for candidate in candidates.prefix(Self.maximumReciprocalAccessibilityChildren) {
            guard let projected = Self.projectVisibleBZCandidate(candidate,
                                                                   presentation: presentation,
                                                                   camera: camera,
                                                                   viewport: viewport) else { continue }
            let candidateLabel = candidate.point.label.isEmpty ? "Unnamed landmark" : candidate.point.label
            let type = Self.reciprocalCandidateTypeName(candidate.type)
            let coordinates = Self.reciprocalFractionDescription(candidate.point.frac)
            let summary = "\(candidateLabel), \(type), fractional coordinates \(coordinates)"
            descriptors.append(ReciprocalAccessibilityDescriptor(
                candidate: candidate,
                screenPoint: projected.point,
                screenRadius: projected.screenRadius,
                label: "Reciprocal landmark: \(summary)",
                value: summary,
                help: "Activate to append \(summary) to the k-path."))
        }
        return descriptors
    }

    func focusReciprocalAccessibilityCandidate(_ descriptor: ReciprocalAccessibilityDescriptor) {
        guard let current = reciprocalAccessibilityDescriptors(viewport: descriptorViewport())
            .first(where: { $0 == descriptor }) else {
            clearReciprocalHover()
            return
        }
        reciprocalHoverCandidate = current.candidate
        reciprocalHoverCursor = current.screenPoint
        updateTransientTooltip()
    }

    func activateReciprocalAccessibilityCandidate(_ descriptor: ReciprocalAccessibilityDescriptor) -> Bool {
        let current = reciprocalAccessibilityDescriptors(viewport: descriptorViewport())
            .first(where: { $0 == descriptor })
        guard let current else { return false }
        return appendReciprocalCandidate(current.candidate)
    }

    func clearReciprocalAccessibilityFocus() {
        clearReciprocalHover()
    }

    func descriptorViewport() -> SIMD2<Float> {
        SIMD2<Float>(Float(canvas.bounds.width), Float(canvas.bounds.height))
    }

    @discardableResult
    func appendReciprocalCandidate(_ candidate: BZCandidate) -> Bool {
        guard isReciprocalPathEditing,
              finite(candidate.point.frac) else { return false }
        state.append(candidate.point)
        // SideBarState.append owns duplicate suppression, cap enforcement,
        // undo, and provenance. Keep this scene mirror identical to mouse picks.
        scene.kPathPoints = state.kPathPoints
        setNeedsRender()
        return true
    }

    /// Reciprocal k-path edit click handler. Edit mode OFF → returns false (not
    /// consumed) so atom picking proceeds. Edit mode ON → always consumed (so atom
    /// selection never fires); builds the BZ (cached per loaded/frame scene), maps
    /// candidates with BZPresentation, appends the picked landmark unless it exactly
    /// repeats the current last node, enforces the 1024 cap, and syncs state+scene +
    /// requests a render.
    func handleReciprocalPathClick(at click: SIMD2<Float>, viewport: SIMD2<Float>) -> Bool {
        guard state.editKPathOnBZ else { return false }
        // Consume the click even on a miss so atom selection never occurs.
        let (candidates, presentation) = editorLandmarks()
        guard let presentation else {
            setNeedsRender()
            return true
        }
        let cam = renderCamera()
        if let cand = Self.pickBZCandidate(candidates: candidates, presentation: presentation,
                                           camera: cam, viewport: viewport, click: click) {
            _ = appendReciprocalCandidate(cand)
        } else {
            // Push the (possibly edited) route into the scene and re-render.
            scene.kPathPoints = state.kPathPoints
            setNeedsRender()
        }
        return true
    }

    /// Update only the overlay for reciprocal-space hover. Pointer movement must
    /// not enter the route editor or trigger a Metal redraw.
    func handleReciprocalPathHover(at point: SIMD2<Float>?, viewport: SIMD2<Float>) {
        guard state.editKPathOnBZ, scene.isCrystal else {
            clearReciprocalHover()
            return
        }
        guard let point,
              validReciprocalViewport(viewport),
              point.x.isFinite, point.y.isFinite,
              point.x >= 0, point.x <= viewport.x,
              point.y >= 0, point.y <= viewport.y else {
            clearReciprocalHover()
            return
        }
        let (candidates, presentation) = editorLandmarks()
        guard let presentation, validBZPresentation(presentation) else {
            clearReciprocalHover()
            return
        }
        let candidate = Self.pickBZCandidate(candidates: candidates,
                                             presentation: presentation,
                                             camera: renderCamera(),
                                             viewport: viewport,
                                             click: point)
        guard let candidate, finite(candidate.point.frac) else {
            clearReciprocalHover()
            return
        }
        reciprocalHoverCandidate = candidate
        reciprocalHoverCursor = point
        updateTransientTooltip()
    }

    /// Highlight the route node at `index` in the BZ viewport, linking the
    /// sidebar route list's selection to the rendered k-path overlay. Pass nil
    /// to clear. The renderer draws the selected node as a larger green cross;
    /// out-of-range indices are a safe no-op there. This is the hook the
    /// SidebarState/UI invokes on selection (it sets this from a callback).
    func selectKPathNode(_ index: Int?) {
        selectedRouteNodeIndex = index
        renderer?.selectedKPathNode = index
        renderer2D?.selectedKPathNode = index
        setNeedsRender()
    }

    func validBZPresentation(_ presentation: BZPresentation) -> Bool {
        finite(presentation.center) && presentation.inv.isFinite && presentation.inv > 0
            && finite(presentation.reciprocal.a)
            && finite(presentation.reciprocal.b)
            && finite(presentation.reciprocal.c)
             && BrillouinZone.isFiniteInvertible(simd_float3x3(
                columns: (presentation.reciprocal.a,
                          presentation.reciprocal.b,
                          presentation.reciprocal.c)))
    }

    static func reciprocalGeometryChanged(from old: Scene, to new: Scene) -> Bool {
        guard old.cell?.a != new.cell?.a || old.cell?.b != new.cell?.b
                || old.cell?.c != new.cell?.c else {
            guard old.baseAtoms.count == new.baseAtoms.count else { return true }
            return zip(old.baseAtoms, new.baseAtoms).contains {
                $0.coord != $1.coord || $0.atomicNumber != $1.atomicNumber
            }
        }
        return true
    }

    func validReciprocalViewport(_ viewport: SIMD2<Float>) -> Bool {
        viewport.x.isFinite && viewport.y.isFinite && viewport.x > 0 && viewport.y > 0
    }

    func reciprocalPresentationSignature(for scene: Scene)
        -> (center: SIMD3<Float>, inv: Float)? {
        guard bzEditCache.epoch == bzEpoch, let bz = bzEditCache.bz else { return nil }
        let presentation = BZPresentation(bz: bz, scene: scene)
        guard validBZPresentation(presentation) else { return nil }
        return (presentation.center, presentation.inv)
    }

    func reciprocalPresentationChanged(
        from before: (center: SIMD3<Float>, inv: Float)?,
        to after: (center: SIMD3<Float>, inv: Float)?) -> Bool {
        switch (before, after) {
        case (nil, nil): return false
        case (nil, _), (_, nil): return true
        case let (before?, after?):
            return before.center != after.center || before.inv != after.inv
        }
    }

    func finite(_ vector: SIMD3<Float>) -> Bool {
        vector.x.isFinite && vector.y.isFinite && vector.z.isFinite
    }

    func finite(_ vector: SIMD2<Float>) -> Bool {
        vector.x.isFinite && vector.y.isFinite
    }

    func reciprocalTooltipLabel() -> LabelOverlayView.Label? {
        guard state.editKPathOnBZ,
              let candidate = reciprocalHoverCandidate,
              let cursor = reciprocalHoverCursor,
              finite(cursor), finite(candidate.point.frac) else { return nil }
        let label = candidate.point.label.isEmpty ? "K" : String(candidate.point.label.prefix(64))
        let type: String
        switch candidate.type {
        case .center: type = "Gamma"
        case .edge: type = "vertex"
        case .line: type = "edge midpoint"
        case .polyface: type = "face center"
        }
        let f = candidate.point.frac
        let coordinates = String(format: "(%.4f, %.4f, %.4f)", f.x, f.y, f.z)
        return LabelOverlayView.Label(symbol: "\(label)\n\(type)\n\(coordinates)",
                                      x: CGFloat(cursor.x + 14), y: CGFloat(cursor.y + 14),
                                      style: .tooltip)
    }

    func clearReciprocalHover() {
        let hadHover = reciprocalHoverCandidate != nil || reciprocalHoverCursor != nil
        reciprocalHoverCandidate = nil
        reciprocalHoverCursor = nil
        if hadHover || labelOverlay.labels.contains(where: { $0.style == .tooltip }) {
            updateTransientTooltip()
        }
    }

    /// Replace only the transient tooltip entry. Persistent atom and route labels
    /// remain untouched during pointer movement.
    func updateTransientTooltip() {
        var labels = labelOverlay.labels.filter { $0.style != .tooltip }
        if let tooltip = reciprocalTooltipLabel() {
            labels.append(tooltip)
        }
        if labels != labelOverlay.labels {
            labelOverlay.labels = labels
        }
    }

    func frameReciprocalEditor(viewport requestedViewport: SIMD2<Float>? = nil) -> Bool {
        let viewport = requestedViewport
            ?? SIMD2<Float>(Float(canvas.bounds.width), Float(canvas.bounds.height))
        // A view can be transiently zero-sized while its window is being laid out.
        // Use the established entry fallback in that case; a valid resize callback
        // always supplies its actual logical viewport.
        let fitViewport = validReciprocalViewport(viewport) ? viewport : SIMD2<Float>(800, 600)
        let (candidates, presentation) = editorLandmarks()
        guard let bz = bzEditCache.bz,
              !candidates.isEmpty,
              let presentation,
              validBZPresentation(presentation),
              let framed = presentation.framedCamera(bz: bz, current: camera,
                                                     viewport: fitViewport) else { return false }
        reciprocalEditorFrameCount += 1
        camera = framed
        return true
    }

    /// Scene/frame installation must never restore a camera captured for the old
    /// structure. It also drops the one transient hover candidate.
    func clearReciprocalFocusForSceneReplacement() {
        reciprocalStructureCamera = nil
        reciprocalStructureDisplayMode = nil
        reciprocalStructureShowBZ = nil
        reciprocalStructureOrthographic = nil
        lastEditKPathOnBZ = false
        reciprocalHoverCandidate = nil
        reciprocalHoverCursor = nil
        selectedRouteNodeIndex = nil
        renderer?.showBZLandmarks = false
        canvas.invalidateReciprocalAccessibilityFocus()
    }

    func rejectReciprocalEditor(reason: String = "Brillouin zone unavailable for this cell.") {
        let wasSyncingState = isSyncingState
        isSyncingState = true
        defer { isSyncingState = wasSyncingState }
        state.reciprocalEditorStatusText = reason
        state.editKPathOnBZ = false
        lastEditKPathOnBZ = false

        if let mode = reciprocalStructureDisplayMode {
            state.displayMode = mode
            scene.displayMode = mode
        }
        if let showBZ = reciprocalStructureShowBZ {
            state.showBrillouinZone = showBZ
            scene.showBrillouinZone = showBZ
        }
        if let savedCamera = reciprocalStructureCamera {
            camera = savedCamera
            state.orthographic = reciprocalStructureOrthographic ?? !savedCamera.perspective
        }
        scene.camera = camera
        refreshStandardCrystalViewAvailability()
        reciprocalStructureCamera = nil
        reciprocalStructureDisplayMode = nil
        reciprocalStructureShowBZ = nil
        reciprocalStructureOrthographic = nil
        renderer?.showBZLandmarks = false
        clearReciprocalHover()
        canvas.invalidateReciprocalAccessibilityFocus()
        if window.firstResponder === canvas {
            window.makeFirstResponder(nil)
        }
        updateContentVisibility()
        refreshDelegate()
        setNeedsRender()
    }
}
