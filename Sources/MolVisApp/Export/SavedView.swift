/// What a saved view or project restores besides the scene.
struct SavedView: Codable {
    var camera: Camera?
    var cameraBookmarks = [CameraBookmark?](repeating: nil, count: CameraBookmark.slotCount)
    var kPathSampling = 20
    /// nil in files of older versions. The settings of the window stay then.
    var analysis: AnalysisSettings?
}

/// Settings of the analysis sections and of the playback bar. They decide how the data is evaluated
/// and played, so they belong to a saved view, although the scene does not need them.
struct AnalysisSettings: Codable, Equatable {
    var coordinationEnabled = false
    var coordinationRadiusScale = CoordinationAnalyzer.defaultRadiusScale
    var showCoordinationColors = false

    var energyWindowEnabled = false
    var energyWindowMin: Float = -10
    var energyWindowMax: Float = 10
    var fermiShift: Float = 0

    var xrdWavelengthIndex = 0
    var xrdMaxTwoTheta: Float = 120
    var xrdFWHM: Float = 0.5
    var xrdShowLabels = true
    var xrdUseElectronDensity = false

    var regionShape = RegionShape.box
    var regionCenter = SIMD3<Float>(0, 0, 0)
    var regionHalfExtents = SIMD3<Float>(2, 2, 2)
    var regionRadius: Float = 2

    var playbackSpeed: Float = 1
    var loopPlayback = false
    var showTrajectoryTrails = false
    var alignTrajectory = false

    /// With every number inside the range of its control.
    var limited: AnalysisSettings {
        var settings = self
        settings.coordinationRadiusScale = coordinationRadiusScale.limited(to: 0.5...2)
        settings.energyWindowMin = energyWindowMin.limited(to: -10_000...10_000)
        settings.energyWindowMax = energyWindowMax.limited(to: -10_000...10_000)
        settings.fermiShift = fermiShift.limited(to: -5...5)
        settings.xrdWavelengthIndex = xrdWavelengthIndex.limited(to: 0...(PowderXRD.wavelengthOptions.count - 1))
        settings.xrdMaxTwoTheta = xrdMaxTwoTheta.limited(to: 10...160)
        settings.xrdFWHM = xrdFWHM.limited(to: 0.05...2)
        for axis in 0..<3 {
            settings.regionCenter[axis] = regionCenter[axis].limited(to: -1000...1000)
            settings.regionHalfExtents[axis] = regionHalfExtents[axis].limited(to: 0.1...1000)
        }
        settings.regionRadius = regionRadius.limited(to: 0.1...1000)
        settings.playbackSpeed = playbackSpeed.limited(to: 0.1...20)
        return settings
    }
}

extension AnalysisSettings {
    init(_ state: SideBarState) {
        coordinationEnabled = state.coordinationEnabled
        coordinationRadiusScale = state.coordinationRadiusScale
        showCoordinationColors = state.showCoordinationColors
        energyWindowEnabled = state.energyWindowEnabled
        energyWindowMin = state.energyWindowMin
        energyWindowMax = state.energyWindowMax
        fermiShift = state.fermiShift
        xrdWavelengthIndex = state.xrdWavelengthIndex
        xrdMaxTwoTheta = state.xrdMaxTwoTheta
        xrdFWHM = state.xrdFWHM
        xrdShowLabels = state.xrdShowLabels
        xrdUseElectronDensity = state.xrdUseElectronDensity
        regionShape = state.regionShape
        regionCenter = state.regionCenter
        regionHalfExtents = state.regionHalfExtents
        regionRadius = state.regionRadius
        playbackSpeed = state.playbackSpeed
        loopPlayback = state.loopPlayback
        showTrajectoryTrails = state.showTrajectoryTrails
        alignTrajectory = state.alignTrajectory
    }

    /// Sets the controls. They report the change together, so the work behind them is done once.
    func install(in state: SideBarState) {
        guard self != AnalysisSettings(state) else { return }
        let (onChange, onRegionChange) = (state.onChange, state.onRegionChange)
        (state.onChange, state.onRegionChange) = (nil, nil)
        state.coordinationEnabled = coordinationEnabled
        state.coordinationRadiusScale = coordinationRadiusScale
        state.showCoordinationColors = showCoordinationColors
        state.energyWindowEnabled = energyWindowEnabled
        state.energyWindowMin = energyWindowMin
        state.energyWindowMax = energyWindowMax
        state.fermiShift = fermiShift
        state.xrdWavelengthIndex = xrdWavelengthIndex
        state.xrdMaxTwoTheta = xrdMaxTwoTheta
        state.xrdFWHM = xrdFWHM
        state.xrdShowLabels = xrdShowLabels
        state.xrdUseElectronDensity = xrdUseElectronDensity
        state.regionShape = regionShape
        state.regionCenter = regionCenter
        state.regionHalfExtents = regionHalfExtents
        state.regionRadius = regionRadius
        state.playbackSpeed = playbackSpeed
        state.loopPlayback = loopPlayback
        state.showTrajectoryTrails = showTrajectoryTrails
        state.alignTrajectory = alignTrajectory
        (state.onChange, state.onRegionChange) = (onChange, onRegionChange)
        onChange?()
        onRegionChange?()
    }
}
