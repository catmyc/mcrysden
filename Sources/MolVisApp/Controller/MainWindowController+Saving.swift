import AppKit
import UniformTypeIdentifiers

/// Saving the open document as a state or a project.
extension MainWindowController {
    /// What the window shows, if this app has saved it. nil for a structure file.
    var savedFormat: SavedFormat? { documentURL.flatMap(SavedFormat.init) }

    /// The name of the document without its extension, offered for every file that is written.
    var documentName: String {
        (documentURL ?? sourceURL)?.deletingPathExtension().lastPathComponent ?? "structure"
    }

    func askAndSave(as format: SavedFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = documentName
        panel.allowedContentTypes = [UTType(filenameExtension: format.rawValue) ?? .json]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            save(format, to: url)
        }
    }

    /// Writes the file. The window stands for it from then on.
    func save(_ format: SavedFormat, to url: URL) {
        do {
            try App.validateGUIWriteDestination(url, source: sourceURL)
            switch format {
            case .state: try saveState(to: url)
            case .project: try ProjectStore.save(sceneToSave, view: savedView, to: url)
            }
        } catch {
            return presentError(error, title: "\(url.lastPathComponent) could not be saved")
        }
        documentURL = url
        documentDidChange()
        owner?.viewer(self, didOpen: url)
        confirm("Saved \(url.lastPathComponent).")
    }

    /// Writes the view to a state file, which names the structure file.
    internal func saveState(to url: URL) throws {
        try StateStore.save(sceneToSave, view: savedView, sourceURL: sourceURL, to: url)
    }

    /// The parts of the view that the scene does not hold.
    var savedView: SavedView {
        SavedView(camera: camera, cameraBookmarks: cameraBookmarks, kPathSampling: state.kPathSampling,
                  analysis: AnalysisSettings(state))
    }

    /// The scene with the rotation of the band surface, which only its plot knows.
    private var sceneToSave: Scene {
        var snapshot = scene
        snapshot.bandSurfaceOrientation = BandSurfaceOrientation(
            azimuthDegrees: bandSurfaceView.azimuthDegrees,
            elevationDegrees: bandSurfaceView.elevationDegrees)
        return snapshot
    }
}
