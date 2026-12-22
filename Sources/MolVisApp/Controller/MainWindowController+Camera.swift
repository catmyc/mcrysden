import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Camera framing, standard views and bookmarks.
extension MainWindowController {
    /// Install exactly the supported number of document-scoped bookmark slots.
    /// StateStore normally supplies three entries, but malformed/legacy callers
    /// are padded or truncated here so no later action can index outside bounds.
    func installCameraBookmarks(_ bookmarks: [CameraBookmark?]) {
        var installed = Array<CameraBookmark?>(repeating: nil, count: CameraBookmark.slotCount)
        for index in installed.indices where bookmarks.indices.contains(index) {
            installed[index] = bookmarks[index]
        }
        cameraBookmarks = installed
        state.syncCameraBookmarkSlots(installed)
    }

    func renderCamera() -> Camera {
        // Mirror Renderer.encode: 2D display modes force identity rotation and
        // orthographic projection so the hit-test projects to the same pixels.
        if scene.displayMode.is2D {
            var cam = camera
            cam.rotation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
            cam.perspective = false
            return cam
        }
        return camera
    }

    func cameraBookmarkSlotIsValid(_ slot: Int) -> Bool {
        cameraBookmarks.indices.contains(slot) && slot < CameraBookmark.slotCount
    }

    /// Save the current live camera into one document slot. Validate before
    /// replacing anything so a malformed camera cannot destroy a good bookmark.
    @discardableResult
    internal func saveCameraBookmark(at slot: Int) -> Bool {
        guard cameraBookmarkSlotIsValid(slot),
              let name = state.cameraBookmarkSaveName(at: slot) else { return false }
        guard let validated = try? Camera.validated(camera) else { return false }
        cameraBookmarks[slot] = CameraBookmark(name: name, camera: validated)
        state.setCameraBookmarkName(at: slot, to: name)
        state.setCameraBookmarkOccupied(at: slot, true)
        return true
    }

    /// Recall a bookmark transactionally. Validation is performed on a local
    /// copy; failure returns before touching the live camera or sidebar state.
    /// The validated stored presentation is installed only after validation so
    /// recall does not accidentally reframe, align, or alter saved fields.
    @discardableResult
    internal func recallCameraBookmark(at slot: Int) -> Bool {
        guard cameraBookmarkSlotIsValid(slot), let bookmark = cameraBookmarks[slot] else {
            return false
        }
        let candidate = bookmark.camera
        guard let validated = try? Camera.validated(candidate) else { return false }

        clearTransientViewHighlights()
        camera = validated
        // orthographic is a UI mirror, not a second source of camera truth. Fence
        // its synchronous didSet callback so recalling a slot cannot recurse back
        // through syncFromState or overwrite the just-restored camera.
        let wasSyncingState = isSyncingState
        isSyncingState = true
        state.orthographic = !validated.perspective
        isSyncingState = wasSyncingState
        scene.camera = validated
        setNeedsRender()
        return true
    }

    /// Empty a document bookmark slot while retaining the displayed name for a
    /// predictable next save. Invalid indices are harmless no-ops.
    internal func clearCameraBookmark(at slot: Int) {
        guard cameraBookmarkSlotIsValid(slot) else { return }
        cameraBookmarks[slot] = nil
        // Keep a meaningful edited name for the next save; a blank/whitespace
        // draft falls back to the stable slot default instead.
        if let name = state.cameraBookmarkSaveName(at: slot) {
            state.setCameraBookmarkName(at: slot, to: name)
        }
        state.setCameraBookmarkOccupied(at: slot, false)
    }

    func applyCameraForNewSceneIfNeeded() {
        // The scene owns the canonical default-framing rule (atoms AND grid); use it
        // so the window, PNG export and vector export all agree on framing.
        camera = scene.defaultCamera()
        setNeedsRender()
    }

    /// Recompute the runtime-only standard-view availability. The reciprocal
    /// editing flag includes the short transition in which the sidebar has already
    /// changed but the controller has not yet committed `lastEditKPathOnBZ`.
    func refreshStandardCrystalViewAvailability() {
        state.refreshStandardCrystalViewAvailability(
            cell: scene.cell,
            reciprocalEditing: state.editKPathOnBZ || lastEditKPathOnBZ)
    }

    /// Align the camera to a standard crystallographic direction. Validation is
    /// performed before touching the live camera, and alignment happens on a copy,
    /// so every rejected action leaves the camera byte-for-byte unchanged.
    @discardableResult
    func alignToStandardCrystalView(_ view: StandardCrystalView) -> Bool {
        guard !state.editKPathOnBZ, !lastEditKPathOnBZ,
              !state.displayMode.is2D, !scene.displayMode.is2D,
              let cell = scene.cell,
              Camera.standardCrystalViewUnavailableReason(cell: cell) == nil else {
            refreshStandardCrystalViewAvailability()
            return false
        }

        let original = camera
        var aligned = original
        do {
            try aligned.align(to: view, cell: cell)
        } catch {
            // Alignment is transactional: the live camera has not been touched,
            // and the failed copy is discarded.
            refreshStandardCrystalViewAvailability()
            return false
        }
        // `align` is an orientation operation. Keep these presentation fields
        // explicit here as a defensive contract at the controller boundary.
        aligned.center = original.center
        aligned.distance = original.distance
        aligned.perspective = original.perspective

        clearTransientViewHighlights()
        camera = aligned
        scene.camera = camera
        refreshStandardCrystalViewAvailability()
        setNeedsRender()
        return true
    }

    /// Clear camera/editor overlays that represent a transient viewport focus.
    /// A standard-view change is a view reset for this purpose: route-node
    /// selection must not remain highlighted after the camera moves.
    func clearTransientViewHighlights() {
        clearReciprocalHover()
        canvas.invalidateReciprocalAccessibilityFocus()
        state.notifyViewReset()
        selectedRouteNodeIndex = nil
        renderer?.selectedKPathNode = nil
        renderer2D?.selectedKPathNode = nil
    }

    /// Reset the view: reframe the camera on the structure (center on the
    /// centroid, distance fit to the bounding sphere, rotation cleared) — the
    /// same framing a freshly-opened file gets (spec §6).
    ///
    /// NOTE (per user request): this intentionally resets the CAMERA only —
    /// lighting, background and the display mode are preserved. The brief asked
    /// for "reframe only", and other tests depend on resetView() not touching
    /// appearance state. Reset lighting/background separately via the sidebar.
    func resetView() {
        clearTransientViewHighlights()
        camera.rotation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        applyCameraForNewSceneIfNeeded()
        // applyCameraForNewSceneIfNeeded() replaces the camera with
        // scene.defaultCamera(), whose projection defaults to orthographic — restore
        // the user's choice from state.orthographic, exactly as reframeForDisplayMode
        // does on a real 2D↔3D transition.
        camera.perspective = !state.orthographic
    }

    /// Reframe the camera when the display mode changes so the structure always
    /// fills the viewport.  The 2D path uses a fixed identity rotation + orthographic
    /// projection but keeps the user's distance/orientation, while 3D uses the
    /// orbit camera — both derive their center and scale from the structure's
    /// bounding sphere so a switch never produces a tiny off-centre blob.
    ///
    /// Same-mode changes (e.g. ballStick↔spaceFill, or line2D↔point2D) do NOT
    /// reframe — only a real 2D↔3D transition does. The projection choice
    /// (perspective vs orthographic, driven by `state.orthographic`) is preserved
    /// across the transition: `applyCameraForNewSceneIfNeeded` resets the camera
    /// to the framing default (always orthographic), so we restore the user's
    /// projection afterward.
    func reframeForDisplayMode(previous: DisplayMode) {
        guard previous.is2D != scene.displayMode.is2D else { return }
        clearReciprocalHover()
        applyCameraForNewSceneIfNeeded()
        camera.perspective = !state.orthographic
    }
}
