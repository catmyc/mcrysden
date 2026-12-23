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

    func renderCamera() -> Camera { camera.drawn(as: scene.displayMode) }

    var framedRadius: Float { live.framedRadius }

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
        frameScene(from: nil)
    }

    func fitStructure() {
        frameScene(from: camera.rotation)
    }

    /// The scene decides about the framing, so the window and the exports agree. The projection
    /// is the user's choice. Everything is set before the picture is drawn.
    private func frameScene(from rotation: simd_quatf?) {
        var framed = scene.defaultCamera(perspective: !state.orthographic)
        if let rotation { framed.rotation = rotation }
        camera = framed
        live.framedRadius = framed.fittingRadius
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
    }

    /// Shows the scene like a file that was just opened. Only the camera changes: the style, the
    /// lighting, the background and the projection stay as the user has set them.
    func resetView() {
        clearTransientViewHighlights()
        applyCameraForNewSceneIfNeeded()
    }
}
