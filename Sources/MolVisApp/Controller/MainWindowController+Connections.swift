import AppKit

/// Connects the sidebar, the plots and the atom table to the controller. Every closure holds the
/// controller weakly: it owns these views, so a strong reference would keep a closed window alive.
extension MainWindowController {
    func connectViews() {
        // A frame is drawn while the views update, so the message waits until that is over.
        renderer?.onProblem = { [weak self] problem in
            DispatchQueue.main.async { self?.shell.model.show(.refusal(problem)) }
        }
        connectViewSettings()
        connectReciprocalSpace()
        connectAnalysis()
        connectAnimation()
        connectStructureTools()
        connectPlots()
        connectAtomTable()
    }

    private func connectViewSettings() {
        state.onChange = { [weak self] in self?.syncFromState() }
        state.onPickBackgroundImage = { [weak self] in self?.pickBackgroundImage() }
        state.onResetView = { [weak self] in self?.resetView() }
        state.onStandardCrystalView = { [weak self] view in self?.alignToStandardCrystalView(view) }
        state.onSaveCameraBookmark = { [weak self] slot in self?.saveCameraBookmark(at: slot) }
        state.onRecallCameraBookmark = { [weak self] slot in self?.recallCameraBookmark(at: slot) }
        state.onClearCameraBookmark = { [weak self] slot in self?.clearCameraBookmark(at: slot) }
        state.onSaveProject = { [weak self] url in self?.save(.project, to: url) }
    }

    private func connectReciprocalSpace() {
        state.onExportKPath = { [weak self] path, format in
            guard let self else { return }
            exportKPath(kPathForExport(path), format)
        }
        state.onImportKPath = { [weak self] in self?.chooseKPathFile() }
        state.onResetKPath = { [weak self] in self?.resetKPathDefault() }
        state.onSelectKPathNode = { [weak self] index in self?.selectKPathNode(index) }
        state.onBandSurfaceClosestCount = { [weak self] count in
            guard let self, let mesh = scene.bandStructure, mesh.isMesh else { return }
            let keys = BandSurfaceBuilder.closestBands(mesh, count: count,
                                                       bandOffset: scene.bandSurface?.bandOffset ?? 0)
            state.bandSurfaceBandSelection = Set(keys)
        }
    }

    private func connectAnalysis() {
        state.onRegionChange = { [weak self] in self?.recomputeRegionIntegration() }
        state.onComputeWholeField = { [weak self] in self?.computeWholeFieldIntegration() }
        state.onShowAtomTable = { [weak self] in self?.showAtomTable() }
        state.onShowNeighborTable = { [weak self] in self?.showNeighborTable() }
        state.onShowPolyhedronTable = { [weak self] in self?.showPolyhedronTable() }
        state.onShowComparison = { [weak self] in self?.chooseComparisonReference() }
        state.onClearComparison = { [weak self] in self?.clearComparison() }
        state.onExportComparisonCSV = { [weak self] in self?.exportComparisonCSV() }
        state.onExportDistributionCSV = { [weak self] result in self?.exportDistributionCSV(result) }
        state.onExportElectronicAnalysisText = { [weak self] report in
            self?.exportElectronicAnalysisText(report.summaryText)
        }
        state.onExportElectronicAnalysisCSV = { [weak self] report in
            self?.exportElectronicAnalysisCSV(report.csv)
        }
        state.onShowXRDWindow = { [weak self] in self?.showPowderXRD() }
        state.onExportXRDCSV = { [weak self] in self?.exportPowderXRDCSV() }
    }

    private func connectAnimation() {
        state.onSeekToThumbnail = { [weak self] index in self?.seekToFrame(index) }
        state.onExportFrameMetricsCSV = { [weak self] csv in self?.exportFrameMetricsCSV(csv) }
        state.onExportAnimation = { [weak self] url in self?.exportAnimation(to: url) }
        state.onShowFramePlots = { [weak self] in self?.showFramePlots() }
    }

    private func connectStructureTools() {
        state.onApplyBasisTransform = { [weak self] setting in self?.applyBasisTransform(setting) }
        state.onApplyDeformation = { [weak self] in self?.applyDeformation() }
        state.onCutCluster = { [weak self] in self?.cutCluster() }
        state.onBuildSurface = { [weak self] in self?.buildSurfaceCell() }
        state.onSurfaceVacuumChange = { [weak self] in self?.surfaceVacuumDidChange() }
        state.onInsertInterstitial = { [weak self] in self?.insertInterstitialFromState() }
        state.onRemoveSelectedAtoms = { [weak self] in self?.removeSelectedAtoms() }
        state.onSubstituteSelected = { [weak self] in self?.substituteSelectedFromState() }
        state.onDisplaceAtoms = { [weak self] in self?.displaceFromState() }
        state.onApplyLattice = { [weak self] in self?.applyLatticeParameters() }
        state.onResetLattice = { [weak self] in self?.resetLatticeParameters() }
        state.onExportStructure = { [weak self] format in self?.askAndExportStructure(format) }
    }

    /// The pointer in one plot marks the same energy in the other.
    private func connectPlots() {
        bandGrapher.onCursor = { [weak self] cursor in
            guard let self else { return }
            dosGrapher.linkedCursorEnergy = cursor?.energy
            state.electronicStructureCursorText = cursor.map { String(format: "E = %.3f eV", $0.energy) } ?? ""
        }
        dosGrapher.onCursor = { [weak self] cursor in
            guard let self else { return }
            bandGrapher.linkedCursorEnergy = cursor?.energy
            state.electronicStructureCursorText = cursor.map {
                String(format: "E = %.3f eV, DOS = %.3f", $0.energy, $0.dosValue)
            } ?? ""
        }
    }

    private func connectAtomTable() {
        atomTable.onSelectionChange = { [weak self] indices in self?.selectAtomsFromTable(indices) }
        // The table never changes its own copy of the atoms: every edit is checked and applied here.
        atomTable.onCommitEdit = { [weak self] row, columnIdentifier, value in
            guard let self else { return .rejected(reason: "") }
            return commitAtomEdit(row: row, columnIdentifier: columnIdentifier, value: value)
        }
    }

    /// Table rows are sorted, so they carry no pick order. The whole selection is kept, without
    /// the limit of the measurement mode, and only a distance is measured from it: that is the
    /// one measurement where the order does not matter.
    private func selectAtomsFromTable(_ indices: [Int]) {
        let selection = Set(indices).filter(scene.atoms.indices.contains).sorted()
        scene.selectedAtoms = selection
        scene.measurementResult = nil
        if scene.measurementMode == .distance, selection.count == 2 {
            scene.measurementResult = Scene.computeMeasurement(
                mode: .distance, atoms: scene.atoms, selected: selection,
                cell: scene.cell, periodicDim: scene.periodicDim)
        }
        lastSyncedSelection = selection
        setNeedsRender()
    }
}
