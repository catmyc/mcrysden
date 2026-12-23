import Foundation
import simd

/// Saved views (`.mvis-state`): one flat JSON object with everything the user has set and the path of
/// the structure file. The structure itself is not in it; it is read again from that file.
///
/// States of older versions stay readable: a key that is missing keeps what the scene has. Nothing is
/// changed unless the whole file is good, and an error names the key that is not.
enum StateStore {
    private static let sizeLimit = 50 * 1024 * 1024

    // MARK: - Saving

    /// - Parameter sourceURL: The structure file; nil if the scene does not come from one.
    static func save(_ scene: Scene, view: SavedView, sourceURL: URL?, to url: URL) throws {
        try namingFile(url) {
            var file: [String: Any] = ["version": 1, "kPathSampling": view.kPathSampling]
            func store(_ value: Any?, _ key: String) throws {
                guard let value else { return }
                // Foundation does not throw for infinite numbers, it ends the program.
                guard JSONSerialization.isValidJSONObject([value]) else { throw StateProblem("\(key) is not a number") }
                file[key] = value
            }
            try store(sourceURL?.path, "source")
            for setting in SceneSetting.all { try store(try setting.save(scene), setting.key) }
            try store(try view.camera.map { try StateJSON.object($0, "camera") }, "camera")
            try store(try StateJSON.object(try checked(view.cameraBookmarks), "cameraBookmarks"), "cameraBookmarks")
            try store(try view.analysis.map { try StateJSON.object($0, "analysis") }, "analysis")

            try store(try StateJSON.object(scene.kPathPoints, "kPathPoints"), "kPathPoints")
            try store(scene.kPathBreaks.sorted(), "kPathBreaks")
            try store(scene.kPathProvenance.rawValue, "kPathProvenance")
            // The signature tells which structure a generated route belongs to. An edited route
            // belongs to the user.
            if scene.kPathProvenance == .generated { try store(scene.kPathSignature, "kPathSignature") }
            // The points are fractions of the reciprocal cell, so they need the cell to stay in place
            // when the structure file gets another one.
            try store(scene.cell.map { cell in [cell.a, cell.b, cell.c].map { [$0.x, $0.y, $0.z] } }, "kPathInputCell")

            let data = try JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
        }
    }

    // MARK: - Loading

    /// Gives `scene`, which was just read from the structure file, the settings of the state.
    /// Returns what the state holds besides them.
    static func load(into scene: inout Scene, from url: URL) throws -> SavedView {
        try namingFile(url) {
            var file = try readObject(url)
            if let version = file["version"], try StateJSON.wholeNumber(version, "version") > 1 {
                throw StateProblem("it was saved by a newer version of this app")
            }
            // Older versions did not write the factor, because they had only this one.
            if file["bondFactor"] == nil { file["bondFactor"] = Scene.bondFactorOfOldFiles }

            // Work on a copy, so that an error leaves the caller's scene alone.
            var candidate = scene
            for setting in SceneSetting.all {
                if let json = file[setting.key], !(json is NSNull) { try setting.load(json, &candidate) }
            }
            if let route = try SavedRoute(file) { route.install(in: &candidate) }
            var view = SavedView()
            if let json = file["camera"] { view.camera = try StateJSON.decode(json, "camera") }
            if let json = file["cameraBookmarks"] { view.cameraBookmarks = try StateJSON.decode(json, "cameraBookmarks") }
            if let json = file["kPathSampling"] { view.kPathSampling = try StateJSON.wholeNumber(json, "kPathSampling") }
            if let json = file["analysis"] {
                view.analysis = try StateJSON.decode(json, "analysis", defaults: AnalysisSettings())
            }
            view = try checked(view)
            scene = candidate
            return view
        }
    }

    private static func readObject(_ url: URL) throws -> [String: Any] {
        let text = try readCappedText(url, cap: sizeLimit)
        let json: Any
        do {
            json = try JSONSerialization.jsonObject(with: Data(text.utf8))
        } catch {
            throw StateProblem("it is not a JSON file: \(StateJSON.describe(error))")
        }
        // A number such as 1e999 is read as infinity, which would end the program further on.
        guard let object = json as? [String: Any], JSONSerialization.isValidJSONObject(object) else {
            throw StateProblem("it is not a saved view, or a number in it is too large")
        }
        return object
    }

    // MARK: - Checks

    /// Turns the problems found by `work` into errors that name the file.
    private static func namingFile<Result>(_ url: URL, _ work: () throws -> Result) throws -> Result {
        do {
            return try work()
        } catch let problem as StateProblem {
            throw ParseError.parse(path: url.path, line: 0, reason: problem.reason)
        }
    }

    /// Brings the numbers of `view` into their ranges. What cannot be used is an error.
    static func checked(_ view: SavedView) throws -> SavedView {
        SavedView(camera: try view.camera.map { try checked($0, "camera") },
                  cameraBookmarks: try checked(view.cameraBookmarks),
                  kPathSampling: view.kPathSampling.limited(to: 2...200),
                  analysis: view.analysis?.limited)
    }

    private static func checked(_ camera: Camera, _ key: String) throws -> Camera {
        do {
            return try Camera.validated(camera)
        } catch {
            throw StateProblem("\(key) is not valid: \((error as? CameraValidationError)?.reason ?? "\(error)")")
        }
    }

    /// Always as many entries as there are places for bookmarks.
    private static func checked(_ bookmarks: [CameraBookmark?]) throws -> [CameraBookmark?] {
        guard bookmarks.count <= CameraBookmark.slotCount else {
            throw StateProblem("cameraBookmarks has more than \(CameraBookmark.slotCount) entries")
        }
        let empty = [CameraBookmark?](repeating: nil, count: CameraBookmark.slotCount - bookmarks.count)
        return try (bookmarks + empty).enumerated().map { index, bookmark in
            guard let bookmark else { return nil }
            let name = bookmark.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 32 else {
                throw StateProblem("cameraBookmarks[\(index)] must have a name of up to 32 characters")
            }
            return CameraBookmark(name: name, camera: try checked(bookmark.camera, "cameraBookmarks[\(index)]"))
        }
    }
}

/// The k-path of a saved view, and what it needs to fit into another cell.
private struct SavedRoute {
    var points: [KPoint]
    var breaks: Set<Int>
    /// nil in files of older versions, which did not tell generated routes from edited ones.
    var provenance: KPathProvenance?
    var signature: String?
    /// The cell to whose reciprocal axes the points refer.
    var cell: Cell?

    /// nil if the file has no route.
    init?(_ file: [String: Any]) throws {
        guard let json = file["kPathPoints"] else { return nil }
        points = try StateJSON.decode(json, "kPathPoints")
        guard points.count <= 1024, points.allSatisfy({ $0.label.count <= 64 }) else {
            throw StateProblem("kPathPoints has more than 1024 points or a label of more than 64 characters")
        }
        let gaps: [Int] = try file["kPathBreaks"].map { try StateJSON.decode($0, "kPathBreaks") } ?? []
        breaks = Set(gaps)
        guard breaks.count == gaps.count, gaps.allSatisfy({ $0 >= 0 && $0 < points.count - 1 }) else {
            throw StateProblem("kPathBreaks must be different numbers of points that have a next point")
        }
        provenance = try file["kPathProvenance"].map { json in
            let name = try StateJSON.text(json, "kPathProvenance")
            guard let provenance = KPathProvenance(rawValue: name) else {
                throw StateProblem("kPathProvenance '\(name)' is unknown")
            }
            return provenance
        }
        signature = try file["kPathSignature"].map { try StateJSON.text($0, "kPathSignature") }
        cell = try file["kPathInputCell"].map { json in
            let rows: [[Float]] = try StateJSON.decode(json, "kPathInputCell")
            guard rows.count == 3, rows.allSatisfy({ $0.count == 3 }) else {
                throw StateProblem("kPathInputCell must be three vectors")
            }
            let vectors = rows.map { SIMD3<Float>($0[0], $0[1], $0[2]) }
            return Cell(a: vectors[0], b: vectors[1], c: vectors[2])
        }
    }

    /// - Parameter scene: Has the route that was generated for its own structure.
    func install(in scene: inout Scene) {
        switch provenance ?? guessedProvenance(for: scene) {
        case .userEdited:
            if let cell, let current = scene.cell,
               let moved = Scene.remapKPathPoints(points, from: cell, to: current) {
                scene.kPathPoints = moved
            } else {
                scene.kPathPoints = points
            }
            scene.kPathBreaks = breaks
            scene.kPathProvenance = .userEdited
            scene.kPathSignature = nil
        case .generated:
            // For another structure than the saved one, the route generated for it is right.
            guard scene.kPathProvenance != .generated || belongs(to: scene) else { return }
            scene.kPathPoints = points
            scene.kPathBreaks = breaks
            scene.kPathProvenance = .generated
            scene.kPathSignature = signature ?? scene.kPathSignature
        }
    }

    /// Without the information, a route counts as edited, because edits must not get lost, unless it
    /// is the one that the app generates.
    private func guessedProvenance(for scene: Scene) -> KPathProvenance {
        points == scene.kPathPoints && breaks == scene.kPathBreaks ? .generated : .userEdited
    }

    private func belongs(to scene: Scene) -> Bool {
        if let signature, let current = scene.kPathSignature, signature != current { return false }
        guard let cell, let current = scene.cell else { return true }
        return Scene.inputReciprocalBasesMatch(cell, current) == true
    }
}
