import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Band, DOS and band-surface graph wiring and export.
extension MainWindowController {
    /// Pushes the energy window and the Fermi shift into the graphs. Runs on every sync, so it leaves
    /// a graph alone that already shows them.
    func applyGraphSettings() {
        var range: ClosedRange<Float>?
        if state.energyWindowEnabled {
            let low = min(state.energyWindowMin, state.energyWindowMax)
            range = low...max(state.energyWindowMin, state.energyWindowMax)
        }
        if bandGrapher.energyWindow != range { bandGrapher.energyWindow = range }
        if bandGrapher.fermiShift != state.fermiShift { bandGrapher.fermiShift = state.fermiShift }
        if dosGrapher.energyWindow != range { dosGrapher.energyWindow = range }
        if dosGrapher.fermiShift != state.fermiShift { dosGrapher.fermiShift = state.fermiShift }
    }

    /// Works out the band gap and the report. Call when the scene brings other band or DOS data.
    func updateElectronicStructureGraphs() {
        applyGraphSettings()
        state.show(bandGapText(), in: \.bandGapSummary)

        // With both data sets the report links them. No electron count is expected, because
        // neither file says how many there should be.
        var report: ElectronicAnalysisReport?
        if let dos = scene.densityOfStates, let bands = scene.bandStructure {
            report = ElectronicAnalysisPresentation.linkedReport(band: bands, dos: dos)
        } else if let dos = scene.densityOfStates {
            report = ElectronicAnalysisPresentation.dosReport(dos)
        } else if let bands = scene.bandStructure {
            report = ElectronicAnalysisPresentation.bandReport(bands)
        }
        state.show(report, in: \.electronicAnalysisReport)
    }

    private func bandGapText() -> String {
        guard let bands = scene.bandStructure else { return "" }
        guard !bands.isMesh, let gap = BandAnalysis.bandGap(bands) else { return "Eg: no gap data" }
        let kind = gap.isMetallic ? "metallic" : (gap.isDirect ? "direct" : "indirect")
        return String(format: "Eg = %.3f eV (%@)", gap.gap, kind as NSString)
    }

    /// Recompute the band-picker candidates for the displayed mesh and install
    /// the effective selection from the current surface sheets. Called at
    /// install and after frame reloads.
    func refreshBandSurfaceBandUI() {
        guard let surface = scene.bandSurface, let mesh = scene.bandStructure, mesh.isMesh else {
            state.bandSurfaceCandidates = []
            state.setBandSurfaceEffectiveSelection([])
            return
        }
        // Install silently and record the loaded sheets as already built. A sync
        // triggered half-way would rebuild the surface from an empty selection
        // and replace the loaded sheets with none.
        let saved = state.onChange
        state.onChange = nil
        defer { state.onChange = saved }
        state.bandSurfaceCandidates = BandSurfaceBuilder.bandInfos(mesh,
                                                                   bandOffset: surface.bandOffset)
        let displayed = Set(surface.sheets.map { $0.spin * 10_000 + $0.band })
        state.bandSurfaceBandSelection = displayed
        state.setBandSurfaceEffectiveSelection(displayed)
        lastBandSurfaceBuildKey = (displayed, meshContentHash(mesh))
    }

    /// Hands the band, DOS and band-surface data of a new frame to the graph views.
    func showGraphs(of next: Scene, after previous: Scene) {
        func hasGraphs(_ scene: Scene) -> Bool {
            scene.bandStructure != nil || scene.densityOfStates != nil || scene.bandSurface != nil
        }
        guard hasGraphs(next) || hasGraphs(previous) else { return }
        bandGrapher.bandStructure = next.bandStructure
        bandGrapher.highSymmetryIndices = next.bandStructure.map { bands in
            bands.kPoints.indices.filter { !bands.kPoints[$0].label.isEmpty }
        } ?? []
        dosGrapher.densityOfStates = next.densityOfStates
        bandSurfaceView.bandSurface = next.bandSurface
        state.show(hasGraphs(next), in: \.electronicStructureEnabled)
        let chosen = state.bandSurfaceBandSelection
        refreshBandSurfaceBandUI()
        selectBands(chosen)
        updateElectronicStructureGraphs()
    }

    /// Shows the bands that the user picked in the previous frame, as far as this frame has them.
    /// Without such a choice, the sheets that came with the frame stay.
    private func selectBands(_ chosen: Set<Int>) {
        let available = Set(state.bandSurfaceCandidates.map(\.selectionKey))
        let kept = chosen.intersection(available)
        guard !kept.isEmpty, kept != state.bandSurfaceBandSelection else { return }
        state.bandSurfaceBandSelection = kept
        rebuildBandSurface()
    }

    func rebuildBandSurface() {
        guard scene.bandSurface != nil, let mesh = scene.bandStructure, mesh.isMesh,
              let surface = scene.bandSurface, surface.region.count == 4 else { return }
        let selection = state.bandSurfaceBandSelection
        let content = meshContentHash(mesh)
        let key = (selection, content)
        if let last = lastBandSurfaceBuildKey, last == key { return }
        lastBandSurfaceBuildKey = key
        do {
            var opts = BandSurfaceOptions()
            opts.selectedBands = selection
            opts.bandOffset = surface.bandOffset
            let rebuilt = try BandSurfaceBuilder.build(
                bands: mesh, region: Array(surface.region.prefix(3)),
                regionLabels: Array(surface.regionLabels.prefix(3)), options: opts)
            scene.bandSurface = rebuilt
            bandSurfaceView.bandSurface = rebuilt
            state.setBandSurfaceEffectiveSelection(Set(rebuilt.sheets.map { $0.spin * 10_000 + $0.band }))
            updateContentVisibility()
        } catch {
            reportProblem(error, title: "The band surface could not be drawn")
        }
    }

    /// FNV-1a hash over the mesh identity + a few eigenvalues so frame changes
    /// with equal k-point counts still invalidate the rebuild cache.
    func meshContentHash(_ mesh: BandStructure) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        func mix(_ value: UInt64) {
            hash = (hash ^ value) &* 0x100000001b3
        }
        func mixFloat(_ v: Float) { mix(UInt64(v.bitPattern)) }
        mix(UInt64(mesh.kPoints.count))
        mix(UInt64(mesh.nSpin)); mix(UInt64(mesh.nBands)); mix(UInt64(mesh.kPointsPerSpin))
        mixFloat(mesh.fermiEnergy ?? .nan)
        if let first = mesh.kPoints.first, let last = mesh.kPoints.last {
            mixFloat(first.k.x); mixFloat(first.k.y); mixFloat(first.k.z)
            mixFloat(last.k.x); mixFloat(last.k.y); mixFloat(last.k.z)
            for e in first.energies.prefix(4) { mixFloat(e) }
            for e in last.energies.prefix(4) { mixFloat(e) }
        }
        return hash
    }

    // MARK: - Electronic-analysis export

    func exportElectronicAnalysisText(_ text: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "electronic-analysis.txt"
        panel.allowedContentTypes = [.plainText]
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                print("[mcrysden] electronic-analysis text export failed: \(error)")
                self.presentExportError(error, title: "Electronic analysis export failed")
            }
        }
    }

    func exportElectronicAnalysisCSV(_ csv: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "electronic-analysis.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                try csv.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                print("[mcrysden] electronic-analysis CSV export failed: \(error)")
                self.presentExportError(error, title: "Electronic analysis export failed")
            }
        }
    }

    /// Tells the user about a problem that is not the answer to a click, such as a damaged frame
    /// during playback. Without a visible window it only goes to the log.
    func reportProblem(_ error: Error, title: String) {
        print("[mcrysden] \(title): \(error)")
        guard window.isVisible, window.attachedSheet == nil else { return }
        presentExportError(error, title: title)
    }

    func presentExportError(_ error: Error, title: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = (error as? LocalizedError)?.errorDescription
            ?? error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }
}
