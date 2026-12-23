import Foundation

/// One setting of the scene, as a state file holds it.
///
/// `SceneSetting.all` lists everything that a state restores, so nothing can be saved and then
/// forgotten when the file is read. A number outside its range is moved to the nearest limit. A
/// value of the wrong kind is an error that names the key.
struct SceneSetting {
    let key: String
    /// The value in JSON types; nil leaves the key out of the file.
    let save: (Scene) throws -> Any?
    /// Checks the value from the file and puts it into the scene.
    let load: (Any, inout Scene) throws -> Void
    /// A project holds the atoms and bonds themselves, so it does not make them again from these.
    var changesAtoms = false

    /// In the order in which they are applied.
    static let all: [SceneSetting] = {
        // One statement per row: a single array literal of this size is slow to type-check.
        var table = Table()
        table.addAtoms()
        table.flag("showStructure", \.showStructure)
        table.flag("showCellFrame", \.showCellFrame)
        table.flag("showAxes", \.showAxes)
        table.flag("showLabels", \.showLabels)
        table.flag("showBondDistances", \.showBondDistances)
        table.flag("showScaleIndicator", \.showScaleIndicator)
        table.flag("showBrillouinZone", \.showBrillouinZone)
        table.choice("displayMode", \.displayMode, unknown: .ballStick)
        table.choice("repetitionMode", \.repetitionMode, unknown: .unitCell)

        table.number("atomScale", \.atomScale, in: 0.05...1)
        table.number("bondRadius", \.bondRadius, in: 0.001...1)
        table.choice("atomColorScheme", \.atomColorScheme, unknown: .elemental)
        table.elementOverrides()
        table.flag("unicolorBonds", \.unicolorBonds)
        table.text("unicolorBondHex", \.unicolorBondHex)
        table.object("hbondSettings", \.hbondSettings, defaults: HbondSettings()) {
            $0.maxDistance = $0.maxDistance.limited(to: 1.5...4)
            $0.minAngleDegrees = $0.minAngleDegrees.limited(to: 90...180)
        }
        table.object("molecularSurfaceSettings", \.molecularSurfaceSettings, defaults: MolecularSurfaceSettings()) {
            $0.probeRadius = $0.probeRadius.limited(to: 0.5...3)
            $0.opacity = $0.opacity.limited(to: 0...1)
        }
        table.flag("showForces", \.showForces)
        table.number("forceScale", \.forceScale, in: 5...200)

        table.number("opacity", \.opacity, in: 0...1)
        table.number("lineWidth", \.lineWidth, in: 1...10)
        table.number("depthCueingStrength", \.depthCueingStrength, in: 0...1)
        table.number("aoStrength", \.aoStrength, in: 0...1)
        table.count("aoQuality", \.aoQuality, in: 0...3)
        table.number("shadowStrength", \.shadowStrength, in: 0...1)
        table.count("shadowQuality", \.shadowQuality, in: 0...3)
        table.sampleCount()
        table.count("tessellationFactor", \.tessellationFactor, in: 0...64)
        table.flag("cellRodsEnabled", \.cellRodsEnabled)
        table.number("cellRodFactor", \.cellRodFactor, in: 0.1...1)

        table.object("lighting", \.lighting, defaults: Lighting()) {
            $0.ambient = $0.ambient.limited(to: 0...1)
            $0.diffuse = $0.diffuse.limited(to: 0...1)
            $0.specular = $0.specular.limited(to: 0...1)
            $0.shininess = $0.shininess.limited(to: 1...128)
            $0.elevation = $0.elevation.limited(to: -90...90)
        }
        table.list("lights", \.lights, defaults: SceneLightSource(), atMost: MainWindowController.maxSceneLights) { light, _ in
            light.elevation = light.elevation.limited(to: -90...90)
            light.intensity = light.intensity.limited(to: 0...3)
        }
        table.choice("backgroundType", \.backgroundType, unknown: .solid)
        table.text("background", \.background)
        table.text("backgroundBottom", \.backgroundBottom)
        table.backgroundImage()
        table.anaglyph()

        table.addFields()
        table.addPlots()
        table.count("currentFrame", \.currentFrame, in: 0...Int.max)
        return table.rows
    }()

    struct Table {
        private(set) var rows: [SceneSetting] = []

        mutating func add(_ key: String, changesAtoms: Bool = false, save: @escaping (Scene) throws -> Any?,
                          load: @escaping (Any, inout Scene) throws -> Void) {
            rows.append(SceneSetting(key: key, save: save, load: load, changesAtoms: changesAtoms))
        }
    }
}

// MARK: - Kinds of rows

private extension SceneSetting.Table {
    mutating func flag(_ key: String, _ field: WritableKeyPath<Scene, Bool>) {
        add(key, save: { $0[keyPath: field] }, load: { json, scene in
            guard let value = json as? Bool else { throw StateProblem("\(key) must be true or false") }
            scene[keyPath: field] = value
        })
    }

    mutating func number(_ key: String, _ field: WritableKeyPath<Scene, Float>, in range: ClosedRange<Float>) {
        add(key, save: { $0[keyPath: field] }, load: { json, scene in
            scene[keyPath: field] = try StateJSON.number(json, key).limited(to: range)
        })
    }

    mutating func count(_ key: String, _ field: WritableKeyPath<Scene, Int>, in range: ClosedRange<Int>) {
        add(key, save: { $0[keyPath: field] }, load: { json, scene in
            scene[keyPath: field] = try StateJSON.wholeNumber(json, key).limited(to: range)
        })
    }

    mutating func text(_ key: String, _ field: WritableKeyPath<Scene, String>) {
        add(key, save: { $0[keyPath: field] }, load: { json, scene in
            scene[keyPath: field] = try StateJSON.text(json, key)
        })
    }

    /// - Parameter unknown: Stands for a name that only a newer version knows.
    mutating func choice<Choice: RawRepresentable>(_ key: String, _ field: WritableKeyPath<Scene, Choice>,
                                                   unknown: Choice) where Choice.RawValue == String {
        add(key, save: { $0[keyPath: field].rawValue }, load: { json, scene in
            scene[keyPath: field] = Choice(rawValue: try StateJSON.text(json, key)) ?? unknown
        })
    }

    mutating func object<Value: Codable>(_ key: String, _ field: WritableKeyPath<Scene, Value>, defaults: Value,
                                         limit: @escaping (inout Value) -> Void) {
        add(key, save: { try StateJSON.object($0[keyPath: field], key) }, load: { json, scene in
            var value = try StateJSON.decode(json, key, defaults: defaults)
            limit(&value)
            scene[keyPath: field] = value
        })
    }

    mutating func optional<Value: Codable>(_ key: String, _ field: WritableKeyPath<Scene, Value?>, defaults: Value,
                                           limit: @escaping (inout Value) -> Void) {
        add(key, save: { try $0[keyPath: field].map { try StateJSON.object($0, key) } }, load: { json, scene in
            var value = try StateJSON.decode(json, key, defaults: defaults)
            limit(&value)
            scene[keyPath: field] = value
        })
    }

    mutating func list<Item: Codable>(_ key: String, _ field: WritableKeyPath<Scene, [Item]>, defaults: Item,
                                      atMost count: Int, limit: @escaping (inout Item, Scene) -> Void) {
        add(key, save: { try StateJSON.object($0[keyPath: field], key) }, load: { json, scene in
            guard let items = json as? [Any] else { throw StateProblem("\(key) must be a list") }
            scene[keyPath: field] = try items.prefix(count).enumerated().map { index, json in
                var item = try StateJSON.decode(json, "\(key)[\(index)]", defaults: defaults)
                limit(&item, scene)
                return item
            }
        })
    }
}

// MARK: - Rows with their own rules

private extension SceneSetting.Table {
    /// What decides on the atoms and bonds shown. The rows below refer to them, so these come first.
    mutating func addAtoms() {
        add("bondFactor", changesAtoms: true, save: { $0.bondFactor }, load: { json, scene in
            let factor = try StateJSON.number(json, "bondFactor")
            if factor != scene.bondFactor { scene = scene.withBondFactor(factor) }
        })
        add("supercell", changesAtoms: true, save: { [$0.superCell.n1, $0.superCell.n2, $0.superCell.n3] }, load: { json, scene in
            guard let counts = json as? [Any], counts.count == 3 else {
                throw StateProblem("supercell must be three whole numbers")
            }
            let n = try counts.map { try StateJSON.wholeNumber($0, "supercell").limited(to: 1...6) }
            guard n[0] * n[1] * n[2] <= Scene.superCellAtomCap / max(1, scene.atoms.count) else {
                throw StateProblem("the supercell would have more than \(Scene.superCellAtomCap) atoms")
            }
            scene = scene.widenSuperCell(SuperCell(n1: n[0], n2: n[1], n3: n[2]))
        })
        add("slab", changesAtoms: true, save: { try $0.slab.map { try StateJSON.object($0, "slab") } }, load: { json, scene in
            let planes = json as? [String: Any]
            func plane(_ name: String) throws -> Plane {
                var plane = try StateJSON.decode(planes?[name] ?? [:], "slab.\(name)", defaults: Plane(h: 0, k: 0, l: 0))
                (plane.h, plane.k, plane.l) = limitedIndices(plane.h, plane.k, plane.l)
                plane.distance = plane.distance.limited(to: -20...20)
                return plane
            }
            scene = scene.applySlab(Slab(planeA: try plane("planeA"), planeB: try plane("planeB")))
        })
        choice("measurementMode", \.measurementMode, unknown: .none)
        // The atoms may have changed since the state was saved. Then their numbers mean nothing.
        add("selectedAtoms", save: { $0.selectedAtoms }, load: { json, scene in
            guard let numbers = json as? [Any] else { throw StateProblem("selectedAtoms must be a list") }
            let atoms = try numbers.map { try StateJSON.wholeNumber($0, "selectedAtoms") }
            scene.selectedAtoms = atoms.allSatisfy(scene.atoms.indices.contains) ? atoms : []
            scene.measureAgain()
        })
    }

    mutating func elementOverrides() {
        add("elementOverrides", save: { try StateJSON.object($0.elementOverrides, "elementOverrides") }, load: { json, scene in
            let overrides: [Int: ElementOverride] = try StateJSON.decode(json, "elementOverrides")
            scene.elementOverrides = overrides.mapValues { saved in
                var element = saved
                element.covalentRadius = saved.covalentRadius?.limited(to: 0.05...5)
                element.vdwRadius = saved.vdwRadius?.limited(to: 0.05...5)
                element.fontScale = saved.fontScale?.limited(to: 0.1...5)
                return element
            }
        })
    }

    mutating func sampleCount() {
        add("msaaSampleCount", save: { $0.msaaSampleCount }, load: { json, scene in
            let count = try StateJSON.wholeNumber(json, "msaaSampleCount")
            guard MSAASampleCount(rawValue: count) != nil else {
                throw StateProblem("msaaSampleCount must be 1, 2, 4 or 8, not \(count)")
            }
            scene.msaaSampleCount = count
        })
    }

    mutating func backgroundImage() {
        add("backgroundImagePath", save: { $0.backgroundImagePath }, load: { json, scene in
            let path = try StateJSON.text(json, "backgroundImagePath")
            scene.backgroundImagePath = path.isEmpty ? nil : path
        })
    }

    mutating func anaglyph() {
        add("anaglyphMode", save: { $0.anaglyphMode.rawValue }, load: { json, scene in
            let number = try StateJSON.wholeNumber(json, "anaglyphMode")
            guard let mode = AnaglyphMode(rawValue: number) else {
                throw StateProblem("anaglyphMode \(number) is unknown")
            }
            scene.anaglyphMode = mode
        })
    }

    /// Orbitals, levels and planes through a scalar field. The levels follow the chosen orbital.
    mutating func addFields() {
        add("currentOrbital", save: { $0.currentOrbital }, load: { json, scene in
            let requested = max(0, try StateJSON.wholeNumber(json, "currentOrbital"))
            let fields = scene.multiOrbitalFields
            scene.currentOrbital = fields.isEmpty ? requested : min(requested, fields.count - 1)
            if !fields.isEmpty { scene.scalarField = fields[scene.currentOrbital] }
        })
        flag("showIsoSurface", \.showIsoSurface)
        add("isoLevel", save: { $0.isoLevel }, load: { json, scene in
            let level = try StateJSON.number(json, "isoLevel")
            scene.isoLevel = scene.scalarField.map { level.limited(to: $0.minValue...$0.maxValue) } ?? level
        })
        let surface = IsoSurfaceSpec(level: 0, colorHex: "#808080", sign: 1, enabled: true)
        list("isoSurfaces", \.isoSurfaces, defaults: surface, atMost: 8) { surface, scene in
            surface.sign = surface.sign < 0 ? -1 : 1
            // The surface lies at sign * level, so that is what must be in range.
            guard let field = scene.scalarField else { return }
            surface.level = surface.sign * (surface.sign * surface.level).limited(to: field.minValue...field.maxValue)
        }
        optional("clipPlane", \.clipPlane, defaults: ClipPlane()) { plane in
            (plane.h, plane.k, plane.l) = limitedIndices(plane.h, plane.k, plane.l)
            plane.distance = plane.distance.limited(to: -20...20)
        }
        list("volumeSlices", \.volumeSlices, defaults: VolumeSlice(), atMost: 3) { slice, _ in
            (slice.h, slice.k, slice.l) = limitedIndices(slice.h, slice.k, slice.l)
            slice.distance = slice.distance.limited(to: -2...2)
        }
        flag("showColorPlane", \.showColorPlane)
        choice("colorPlaneColormap", \.colorPlaneColormap, unknown: .viridis)
        flag("colorPlaneContourEnabled", \.colorPlaneContourEnabled)
        count("colorPlaneContourCount", \.colorPlaneContourCount, in: 2...20)
    }

    mutating func addPlots() {
        flag("showFermiSurface", \.showFermiSurface)
        flag("showBandSurface", \.showBandSurface)
        optional("bandSurfaceOrientation", \.bandSurfaceOrientation, defaults: BandSurfaceOrientation()) {
            $0.elevationDegrees = $0.elevationDegrees.limited(to: -89...89)
        }
    }
}

/// The range of the controls for Miller indices.
private func limitedIndices(_ h: Int, _ k: Int, _ l: Int) -> (Int, Int, Int) {
    (h.limited(to: -8...8), k.limited(to: -8...8), l.limited(to: -8...8))
}

extension Comparable {
    func limited(to range: ClosedRange<Self>) -> Self {
        min(range.upperBound, max(range.lowerBound, self))
    }
}

// MARK: - JSON

/// What is wrong with a saved file. The store that reads or writes it adds the path.
struct StateProblem: Error {
    let reason: String

    init(_ reason: String) { self.reason = reason }
}

/// Conversions between the values of a JSON file and Swift, with errors that name the key.
enum StateJSON {
    static func number(_ json: Any, _ key: String) throws -> Float {
        guard let value = double(json), Float(value).isFinite else { throw StateProblem("\(key) must be a number") }
        return Float(value)
    }

    static func wholeNumber(_ json: Any, _ key: String) throws -> Int {
        guard let value = double(json), let number = Int(exactly: value) else {
            throw StateProblem("\(key) must be a whole number")
        }
        return number
    }

    static func text(_ json: Any, _ key: String) throws -> String {
        guard let text = json as? String else { throw StateProblem("\(key) must be a text") }
        return text
    }

    /// Foundation takes true and false for 1 and 0. They are no numbers here.
    private static func double(_ json: Any) -> Double? {
        guard let number = json as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.doubleValue
    }

    /// `value` in JSON types.
    static func object<Value: Encodable>(_ value: Value, _ key: String) throws -> Any {
        do {
            return try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: .fragmentsAllowed)
        } catch {
            throw StateProblem("\(key) cannot be saved: \(describe(error))")
        }
    }

    static func decode<Value: Decodable>(_ json: Any, _ key: String) throws -> Value {
        do {
            let data = try JSONSerialization.data(withJSONObject: json, options: .fragmentsAllowed)
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            throw StateProblem("\(key) is not valid: \(describe(error))")
        }
    }

    /// A value of several fields. A field that the version which wrote the file did not have yet
    /// is taken from `defaults`.
    static func decode<Value: Codable>(_ json: Any, _ key: String, defaults: Value) throws -> Value {
        guard let saved = json as? [String: Any], var fields = try object(defaults, key) as? [String: Any] else {
            throw StateProblem("\(key) must be an object")
        }
        fields.merge(saved) { $1 }
        return try decode(fields, key)
    }

    /// The path to the wrong field and what is wrong with it, without the names of Swift types.
    static func describe(_ error: Error) -> String {
        let context: DecodingError.Context
        switch error {
        case DecodingError.typeMismatch(_, let place), DecodingError.valueNotFound(_, let place),
             DecodingError.keyNotFound(_, let place), DecodingError.dataCorrupted(let place):
            context = place
        case EncodingError.invalidValue(let value, let place):
            return "\(place.codingPath.map(\.stringValue).joined(separator: ".")) is \(value)"
        default:
            // The reason from the JSON reader names the line. It is not meant for users, but it says
            // more than "the format is not correct", and it is in English like the rest.
            return (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription
        }
        let path = context.codingPath.map(\.stringValue).joined(separator: ".")
        return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
    }
}
