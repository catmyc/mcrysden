import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// k-path defaults, import and export.
extension MainWindowController {
    /// Default high-symmetry k-path for the active crystal (crystal only).
    /// Uses the canonical path generator with the scene's symmetry analysis.
    /// Maps the path from the standardized reciprocal basis to the input-cell
    /// reciprocal basis. Returns nil for molecules or when symmetry is
    /// unavailable (the caller should then fall back to an empty route).
    static func makeDefaultKPath(for scene: Scene) -> KPath? {
        guard let cell = scene.cell, let symmetry = scene.crystalSymmetry?.symmetry else { return nil }
        let canonical = CanonicalPathGenerator.generate(for: symmetry)
        let mapped = CanonicalPathGenerator.mapToInputReciprocal(canonical, symmetry: symmetry, inputCell: cell)
        return KPath(points: mapped.kPoints, breaks: mapped.breaks)
    }

    /// "Default" control: reinstall the generated high-symmetry route for the
    /// current scene (wired via `state.onResetKPath`). Regenerates the canonical
    /// path from the current symmetry and maps it to the input-cell reciprocal
    /// basis. Sets provenance to `.generated` and records the structure signature.
    func resetKPathDefault() {
        guard let path = Self.makeDefaultKPath(for: scene) else { return }
        // Update the scene first, then publish the sidebar route as one snapshot.
        // Otherwise kPathPoints.didSet synchronously re-enters syncFromState with
        // the previous break set and can briefly mark this generated reset as a
        // user edit.
        scene.kPathPoints = path.points
        scene.kPathBreaks = path.breaks
        scene.kPathProvenance = .generated
        scene.kPathSignature = CanonicalPathGenerator.structureSignature(for: scene.crystalSymmetry?.symmetry)
        let signature = scene.kPathSignature
        state.replaceKPath(points: path.points, breaks: path.breaks, provenance: .generated, signature: signature)
    }

    /// Import a k-path from `url` and install it as the current route. Requires a
    /// crystal structure (a cell) so the route's reciprocal basis is meaningful.
    /// The imported route is marked user-edited (signature cleared) so it is never
    /// auto-regenerated when the structure changes.
    func importKPath(from url: URL) throws {
        guard scene.cell != nil else {
            throw KPathImportError.notAPath(path: url.path, reason: "k-path import requires a crystal structure")
        }
        let imported = try KPathImport.importKPath(from: url)
        let path = imported.path
        // Update the scene first, then publish the sidebar route as one snapshot.
        // Otherwise kPathPoints.didSet synchronously re-enters syncFromState with
        // the previous break set and can briefly pair new points with old breaks.
        scene.kPathPoints = path.points
        scene.kPathBreaks = path.breaks
        scene.kPathProvenance = .userEdited
        scene.kPathSignature = nil
        state.importKPath(points: path.points, breaks: path.breaks)
        // Propagate the imported sampling density only for VASP, which carries an
        // explicit per-segment count; QE/Wannier90/KPF synthesize 20 and must not
        // clobber the existing preference. Clamp to the UI range 2...200; kPathSampling
        // has no didSet onChange, so this does not re-enter syncFromState.
        if imported.format == .vasp {
            state.kPathSampling = min(200, max(2, path.pointsPerSegment))
        }
    }

    /// Install the canonical path from the scene's symmetry analysis into the
    /// scene. Called when the structure changes and the path was auto-generated.
    func regenerateCanonicalPathIfNeeded() {
        guard scene.kPathProvenance == .generated else { return }
        guard let cell = scene.cell else { return }
        scene.installCanonicalPath(cell: cell)
    }

    /// Present a save panel and write the k-path text for the chosen format.
    /// Surfaces export errors (e.g. KPF cannot represent disconnected paths)
    /// to the user via an alert sheet.
    func exportKPath(_ path: KPath, _ format: KPathExportFormat) {
        guard !path.points.isEmpty else { return }
        // Capture the active cell when the save action starts. tpiba_b is a
        // Cartesian reciprocal export, so it must not accidentally use a cell
        // from a later-loaded scene if the save sheet remains open.
        let activeCell = scene.cell
        let panel = NSSavePanel()
        panel.nameFieldStringValue = format.defaultFilename
        panel.allowedContentTypes = format == .vasp ? [] : [.plainText]
        if format == .vasp { panel.allowsOtherFileTypes = true }
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                let text = try KPathExport.export(path, as: format, cell: activeCell)
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                print("[mcrysden] k-path export failed: \(error)")
                self.presentExportError(error)
            }
        }
    }

    /// Stamp the sidebar's current per-segment sampling onto a route before export.
    /// The route arrives from the SideBar built with the KPath default; this applies
    /// the user's preference so the exported point density matches the UI choice.
    func kPathForExport(_ path: KPath) -> KPath {
        var path = path
        path.pointsPerSegment = state.kPathSampling
        return path
    }

    /// Present an export-failure alert as a sheet on the main window.
    func presentExportError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "k-path export failed"
        alert.informativeText = (error as? LocalizedError)?.errorDescription
            ?? error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }

    /// Present an import-failure alert as a sheet on the main window.
    func presentImportError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "k-path import failed"
        alert.informativeText = (error as? LocalizedError)?.errorDescription
            ?? error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }
}
