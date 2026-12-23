/// One sidebar control and the scene value it drives.
///
/// Every control that edits the scene directly has exactly one row in `SceneMirror.all`. A control
/// without a row has no effect, so `SyncTests` compares this table with the two types. Values that
/// need more than a copy (supercell, slab, bond factor, orbital, projection) are handled in
/// `MainWindowController+Sync`.
struct SceneMirror {
    /// Name of the property in `SideBarState`.
    let name: String
    /// Copies the control into the scene and tells whether that changed the scene.
    let push: (SideBarState, inout Scene) -> Bool

    /// Copies every control into `scene`. Returns whether anything changed.
    static func pushAll(from state: SideBarState, into scene: inout Scene) -> Bool {
        var changed = false
        for mirror in all where mirror.push(state, &scene) { changed = true }
        return changed
    }

    static let all: [SceneMirror] = {
        // One statement per row: a single array literal of this size is slow to type-check.
        var table = Table()
        table.add("displayMode", \.displayMode, \.displayMode)
        table.add("showStructure", \.showStructure, \.showStructure)
        table.add("showCellFrame", \.showCellFrame, \.showCellFrame)
        table.add("showAxes", \.showAxes, \.showAxes)
        table.add("showLabels", \.showLabels, \.showLabels)
        table.add("showBondDistances", \.showBondDistances, \.showBondDistances)
        table.add("showScaleIndicator", \.showScaleIndicator, \.showScaleIndicator)
        table.add("showBrillouinZone", \.showBrillouinZone, \.showBrillouinZone)
        table.add("measurementMode", \.measurementMode, \.measurementMode)

        // Atoms and bonds
        table.add("atomScale", \.atomScale, \.atomScale)
        table.add("bondRadius", \.bondRadius, \.bondRadius)
        table.add("atomColorScheme", \.atomColorScheme, \.atomColorScheme)
        table.add("elementOverrides", \.elementOverrides, \.elementOverrides)
        table.add("unicolorBonds", \.unicolorBonds, \.unicolorBonds)
        table.add("unicolorBondHex", \.unicolorBondHex, \.unicolorBondHex)
        table.add("repetitionMode", \.repetitionMode, \.repetitionMode)
        table.add("hbondSettings", \.hbondSettings, \.hbondSettings)
        table.add("molecularSurfaceSettings", \.molecularSurfaceSettings, \.molecularSurfaceSettings)
        table.add("showForces", \.showForces, \.showForces)
        table.add("forceScale", \.forceScale, \.forceScale)

        // Image quality and effects
        table.add("opacity", \.opacity, \.opacity)
        table.add("lineWidth", \.lineWidth, \.lineWidth)
        table.add("depthCueingStrength", \.depthCueingStrength, \.depthCueingStrength)
        table.add("aoStrength", \.aoStrength, \.aoStrength)
        table.add("aoQuality", \.aoQuality, \.aoQuality)
        table.add("shadowStrength", \.shadowStrength, \.shadowStrength)
        table.add("shadowQuality", \.shadowQuality, \.shadowQuality)
        table.add("msaaSampleCount", \.msaaSampleCount, \.msaaSampleCount)
        table.add("tessellationFactor", \.tessellationFactor, \.tessellationFactor)
        table.add("cellRodsEnabled", \.cellRodsEnabled, \.cellRodsEnabled)
        table.add("cellRodFactor", \.cellRodFactor, \.cellRodFactor)

        // Light and background
        table.add("lighting", \.lighting, \.lighting)
        table.add("lights", \.lights, \.lights) { lights, _ in
            Array(lights.prefix(MainWindowController.maxSceneLights))
        }
        table.add("backgroundType", \.backgroundType, \.backgroundType)
        table.add("backgroundHex", \.backgroundHex, \.background)
        table.add("backgroundBottomHex", \.backgroundBottomHex, \.backgroundBottom)
        table.add("backgroundImagePath", \.backgroundImagePath, \.backgroundImagePath)
        table.add("anaglyphMode", \.anaglyphMode, \.anaglyphMode)

        // Scalar fields. The renderer checks whether the data exists, so these are always copied.
        table.add("showIsoSurface", \.showIsoSurface, \.showIsoSurface)
        table.add("isoLevel", \.isoLevel, \.isoLevel)
        table.add("isoSurfaces", \.isoSurfaces, \.isoSurfaces) { surfaces, _ in Array(surfaces.prefix(8)) }
        table.add("clipPlane", \.clipPlane, \.clipPlane) { plane, scene in
            scene.cell == nil ? nil : plane
        }
        table.add("showFermiSurface", \.showFermiSurface, \.showFermiSurface)
        table.add("showColorPlane", \.showColorPlane, \.showColorPlane)
        table.add("colorPlaneColormap", \.colorPlaneColormap, \.colorPlaneColormap)
        table.add("colorPlaneContourEnabled", \.colorPlaneContourEnabled, \.colorPlaneContourEnabled)
        table.add("colorPlaneContourCount", \.colorPlaneContourCount, \.colorPlaneContourCount) { count, _ in
            min(20, max(2, count))
        }
        table.add("volumeSlices", \.volumeSlices, \.volumeSlices) { slices, _ in Array(slices.prefix(3)) }

        // The edited route lives in the sidebar, together with where it came from. It is copied as
        // it is: working the origin out again would mark a generated route restored by undo as edited.
        table.add("kPathPoints", \.kPathPoints, \.kPathPoints)
        table.add("kPathBreaks", \.kPathBreaks, \.kPathBreaks)
        table.add("kPathProvenance", \.kPathProvenance, \.kPathProvenance)
        table.add("kPathSignature", \.kPathSignature, \.kPathSignature)
        return table.rows
    }()

    private struct Table {
        private(set) var rows: [SceneMirror] = []

        /// - Parameter limit: Brings the control's value into the range the scene accepts.
        mutating func add<Value: Equatable>(_ name: String,
                                            _ control: KeyPath<SideBarState, Value>,
                                            _ field: WritableKeyPath<Scene, Value>,
                                            limit: ((Value, Scene) -> Value)? = nil) {
            rows.append(SceneMirror(name: name) { state, scene in
                var value = state[keyPath: control]
                if let limit { value = limit(value, scene) }
                guard scene[keyPath: field] != value else { return false }
                scene[keyPath: field] = value
                return true
            })
        }
    }
}

extension SideBarState {
    /// Shows a scene value in the sidebar. An assignment redraws every view that reads the property,
    /// even when the value is the same, so equal values are left alone.
    func show<Value: Equatable>(_ value: Value, in property: ReferenceWritableKeyPath<SideBarState, Value>) {
        if self[keyPath: property] != value { self[keyPath: property] = value }
    }
}

extension Array {
    /// True when both arrays use the same memory, so they are equal without looking at the elements.
    func sharesStorage(with other: [Element]) -> Bool {
        guard count == other.count else { return false }
        return withUnsafeBufferPointer { mine in
            other.withUnsafeBufferPointer { theirs in mine.baseAddress == theirs.baseAddress }
        }
    }
}
