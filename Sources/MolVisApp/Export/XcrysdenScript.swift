import CoreGraphics
import Foundation
import simd

/// A script for XCrySDen: `scripting::` commands in a Tcl file, as run by `xcrysden --script`.
///
/// Only commands with fixed arguments are read. A script that calculates, repeats or defines
/// something is refused, with the line, before any of it takes effect. Nothing in a script can
/// start another program.
struct XcrysdenScript {
    enum Step {
        case open(URL, ParseFormat?)
        case change((inout Scene) -> Void)
        case export(URL)
    }

    private(set) var steps: [Step] = []
    /// Commands that have no counterpart here, with their lines.
    private(set) var skipped: [String] = []
    /// Size for exported pictures.
    private(set) var pictureSize = CGSize(width: 800, height: 800)

    private let path: String
    private var folder: URL
    private var line = 0
    /// `set myParam(BACKGROUND)` counts from the next `scripting::load_myParam` on.
    private var chosenBackground: String?
    /// The last mode for each kind of display. `scripting::lighting` changes between the two.
    private var solidMode = DisplayMode.ballStick
    private var flatMode = DisplayMode.line2D

    init(_ text: String, path: String, folder: URL,
         environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        self.path = path
        self.folder = folder
        var reader = TclReader(text, environment: environment)
        do {
            while let words = try reader.nextCommand(), words[0] != "exit" {
                line = reader.commandLine
                try add(words)
            }
        } catch let problem as TclReader.Problem {
            throw ParseError.parse(path: path, line: problem.line, reason: problem.reason)
        }
    }

    init(contentsOf url: URL) throws {
        try self.init(try readCappedText(url, cap: 16 * 1024 * 1024), path: url.path,
                      folder: url.deletingLastPathComponent())
    }

    static func isOne(_ url: URL, _ text: String) -> Bool {
        url.pathExtension.lowercased() == "tcl" || text.contains("scripting::")
    }

    var opensFile: Bool { steps.contains { if case .open = $0 { return true } else { return false } } }

    var skippedMessage: String? {
        guard let first = skipped.first else { return nil }
        let others = skipped.count > 4 ? ", and \(skipped.count - 4) more" : ""
        return skipped.count == 1 ? "This command of the script has no counterpart here and was left out: \(first)."
            : "These commands of the script have no counterpart here and were left out: "
                + skipped.prefix(4).joined(separator: ", ") + others + "."
    }

    /// Runs the script. It starts with `shown`, or with the file that it opens.
    func run(on shown: LoadedDocument?, export: (LoadedDocument, URL) throws -> Void) throws -> LoadedDocument {
        var document = shown
        for step in steps {
            if case .open(let url, let format) = step {
                document = try App.readDocument(url, as: format)
                document?.scene.fitCamera(rotation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1))   // XCrySDen's first view
                continue
            }
            guard var current = document else {
                let reason = "the script opens no structure file" + (skippedMessage.map { ". " + $0 } ?? "")
                throw ParseError.parse(path: path, line: 0, reason: reason)
            }
            switch step {
            case .change(let change): change(&current.scene)
            case .export(let url): try export(current, url)
            case .open: break
            }
            document = current
        }
        guard var result = document else {
            throw ParseError.parse(path: path, line: 0, reason: skippedMessage ?? "the script contains no command")
        }
        result.view.camera = result.scene.camera
        if let skippedMessage { result.scene.notices.append(skippedMessage) }
        return result
    }
}

// MARK: - Reading

private extension XcrysdenScript {
    func problem(_ reason: String) -> ParseError { .parse(path: path, line: line, reason: reason) }

    mutating func change(_ change: @escaping (inout Scene) -> Void) { steps.append(.change(change)) }

    mutating func add(_ words: [String]) throws {
        let name = words[0].hasPrefix("::") ? String(words[0].dropFirst(2)) : words[0]
        let arguments = Array(words.dropFirst())
        switch name {
        case "scripting::open": try addOpen(arguments)
        case "scripting::lighting": show(try isOn(arguments) ? solidMode : flatMode)
        case "scripting::displayMode3D": try addSolidMode(arguments)
        case "scripting::displayMode2D": try addFlatMode(arguments)
        case "scripting::display": try addDisplay(arguments)
        case "scripting::displayWindow":
            guard arguments.first == "resize" else { return }
            let width = try integer(arguments, 1), height = try integer(arguments, 2)
            pictureSize = try validated(width, height)
        case "scripting::zoom": try addZoom(arguments)
        case "scripting::rotate": try addRotation(arguments)
        case "scripting::buildCrystal": try addSupercell(arguments)
        case "scripting::printToFile": try addExport(arguments)
        case "scripting::load_myParam":
            if let color = chosenBackground { change { ($0.background, $0.backgroundType) = (color, .solid) } }
        case "scripting::chdir", "cd":
            guard let target = arguments.first else { throw problem("\(name) needs a folder") }
            folder = ScriptRunner.resolvePath(target, workingDirectory: folder)
        case "set": try addVariable(arguments)
        case "scripting::scalarField3D::configure": try addIsosurface(arguments)
        case "scripting::scalarField2D::configure": try addColorPlane(arguments)
        case "scripting::scalarField3D::load", "scripting::scalarField3D::render",
             "scripting::scalarField2D::load", "scripting::scalarField2D::render",
             "wait", "update", "wm", "IsoControl_Hide", "scripting::mainWindow":
            break   // Fields are shown at once here, and the others are about XCrySDen's windows.
        case _ where name.hasPrefix("scripting::"): skipped.append("\(name) (line \(line))")
        default:
            throw problem("'\(name)' is not supported. Scripts can only contain XCrySDen's scripting commands "
                + "with fixed values, without loops, variables or procedures")
        }
    }

    mutating func addOpen(_ arguments: [String]) throws {
        let formats: [String: ParseFormat] = [
            "--xsf": .xsf, "--axsf": .axsf, "--xyz": .xyz, "--pdb": .pdb, "--bxsf": .bxsf, "--pwi": .pwi,
            "--pwo": .pwo, "--crystal_inp": .crystal, "--wien_struct": .struct_, "--gzmat": .gzmat, "--cube": .cube
        ]
        guard let file = arguments.last, !file.hasPrefix("--"), arguments.count <= 2 else {
            throw problem("scripting::open needs one file, with its format in front")
        }
        let format = arguments.count == 2 ? formats[arguments[0]] : nil
        if arguments.count == 2, format == nil { throw problem("the format \(arguments[0]) is not supported") }
        let url = ScriptRunner.resolvePath(file, workingDirectory: folder)
        // XCrySDen has one option for a structure and an animation, whose files differ in their extension.
        steps.append(.open(url, format == .xsf ? ParseFormat.from(url: url) ?? .xsf : format))
    }

    mutating func show(_ mode: DisplayMode) { change { $0.displayMode = mode } }

    mutating func addSolidMode(_ arguments: [String]) throws {
        switch try word(arguments, 0) {
        case let mode where mode.hasPrefix("stick"): solidMode = .wireFrame
        case let mode where mode.hasPrefix("pipe&ball") || mode.hasPrefix("ballstick"): solidMode = .ballStick
        case let mode where mode.hasPrefix("spacefill"): solidMode = .spaceFill
        case let mode: throw problem("there is no 3D display mode \(mode)")
        }
        show(solidMode)
    }

    mutating func addFlatMode(_ arguments: [String]) throws {
        switch try word(arguments, 0) {
        case let mode where mode.hasPrefix("wireframe"): flatMode = .line2D
        case let mode where mode.hasPrefix("pointline"): flatMode = .point2D
        case let mode where mode.hasPrefix("pipe&ball") || mode.hasPrefix("ballstick") || mode.hasPrefix("spacefill"):
            flatMode = .ballStick2D
        case let mode: throw problem("there is no 2D display mode \(mode)")
        }
        show(flatMode)
    }

    /// `display on|off WHAT` and `display as WHAT HOW`. Tcl compares only the start of the names.
    mutating func addDisplay(_ arguments: [String]) throws {
        let what = try word(arguments, 1)
        func names(_ starts: String...) -> Bool { starts.contains { what.hasPrefix($0) } }
        if arguments[0] == "as" {
            let how = try word(arguments, 2)
            if names("crystal-c", "crystal-f", "frame"), how.hasPrefix("rod") || how.hasPrefix("line") {
                return change { $0.cellRodsEnabled = how.hasPrefix("rod") }
            }
            if names("cell-u"), how.hasPrefix("cell") || how.hasPrefix("asym") {
                return change { $0.repetitionMode = how.hasPrefix("cell") ? .unitCell : .asymmetricUnit }
            }
        } else {
            let on = try isOn(arguments)
            if names("coor") { return change { $0.showAxes = on } }
            if names("atom", "label") { return change { $0.showLabels = on } }
            if names("cryst", "cell") { return change { $0.showCellFrame = on } }
            if names("unicol", "unibon") { return change { $0.unicolorBonds = on } }
            if names("force") { return change { $0.showForces = on } }
            if names("molec", "molsurf") { return change { $0.molecularSurfaceSettings.enabled = on } }
            if names("persp") { return change { $0.camera.setPerspective(on) } }
        }
        skipped.append("display \(arguments.joined(separator: " ")) (line \(line))")
    }

    /// Each step makes the picture larger by the given part of its size.
    mutating func addZoom(_ arguments: [String]) throws {
        let isPercent = arguments.first?.hasSuffix("%") == true
        let step = try number(arguments.map { $0.replacingOccurrences(of: "%", with: "") }, 0) / (isPercent ? 100 : 1)
        let factor = pow(1 + step, Double(try count(arguments, 1)))
        guard step > -1, factor > 1e-6, factor < 1e6 else { throw problem("the zoom is out of range") }
        change { $0.camera.distance /= Float(factor) }
    }

    /// The structure turns about axes of the screen: x to the right, y up, z to the viewer.
    mutating func addRotation(_ arguments: [String]) throws {
        let x = SIMD3<Float>(1, 0, 0), y = SIMD3<Float>(0, 1, 0), z = SIMD3<Float>(0, 0, 1)
        let direction = try word(arguments, 0)
        var turns: [(axis: SIMD3<Float>, degrees: Double)] = []
        switch direction {
        case "x": turns = [(x, -(try number(arguments, 1)))]   // XCrySDen turns this one the other way
        case "y": turns = [(y, try number(arguments, 1))]
        case "z": turns = [(z, try number(arguments, 1))]
        case "xy": turns = [(x, try number(arguments, 1)), (y, try number(arguments, 2))]
        case "xz": turns = [(x, try number(arguments, 1)), (z, try number(arguments, 2))]
        case "yz": turns = [(y, try number(arguments, 1)), (z, try number(arguments, 2))]
        default: throw problem("there is no direction '\(direction)' to rotate")
        }
        let repeats = try count(arguments, turns.count + 1)
        change { scene in
            for _ in 0..<repeats {
                for turn in turns {
                    let radians = Float(turn.degrees.truncatingRemainder(dividingBy: 360) * .pi / 180)
                    let turned = scene.camera.rotation * simd_quatf(angle: -radians, axis: turn.axis)
                    scene.camera.rotation = simd_normalize(turned)
                }
            }
        }
    }

    mutating func addSupercell(_ arguments: [String]) throws {
        let cells = try (0..<3).map { arguments.count > $0 ? max(1, try integer(arguments, $0)) : 1 }
        change { scene in
            let dimensions = scene.isCrystal ? scene.periodicDim : 0
            let wanted = SuperCell(n1: dimensions > 0 ? cells[0] : 1, n2: dimensions > 1 ? cells[1] : 1,
                                   n3: dimensions > 2 ? cells[2] : 1)
            scene = scene.widenSuperCell(wanted)
            scene.fitCamera(rotation: scene.camera.rotation)
        }
    }

    func options(_ arguments: [String]) -> [String: String] {
        let pairs = stride(from: 0, to: arguments.count - 1, by: 2).map { (arguments[$0], arguments[$0 + 1]) }
        return Dictionary(pairs) { $1 }
    }

    mutating func addIsosurface(_ arguments: [String]) throws {
        let options = options(arguments)
        if let isShown = options["-isosurface"] {
            let on = try isOn([isShown])
            change { $0.showIsoSurface = on }
        }
        if let text = options["-isolevel"] {
            let level = Float(try number([text], 0))
            let hasBothSigns = try isOn([options["-plusminus"] ?? "0"])
            let single = IsoSurfaceSpec(level: abs(level), colorHex: level < 0 ? "#F27340" : "#4D9EF2",
                                        sign: level < 0 ? -1 : 1, enabled: true)
            change { ($0.isoLevel, $0.isoSurfaces) = (abs(level), hasBothSigns ? [] : [single]) }
        }
        if options["-colorplane"] == "1" { skipped.append("scripting::scalarField3D::configure -colorplane (line \(line))") }
    }

    mutating func addColorPlane(_ arguments: [String]) throws {
        let options = options(arguments)
        if let isShown = options["-colorplane"] {
            let on = try isOn([isShown])
            change { $0.showColorPlane = on }
        }
        if let hasLines = options["-isoline"] {
            let on = try isOn([hasLines])
            change { $0.colorPlaneContourEnabled = on }
        }
        if let text = options["-2Dnisoline"] {
            let count = min(max(try integer([text], 0), 1), 40)
            change { $0.colorPlaneContourCount = count }
        }
    }

    mutating func addExport(_ arguments: [String]) throws {
        guard let file = arguments.first, !file.isEmpty else { throw problem("scripting::printToFile needs a file name") }
        let url = ScriptRunner.resolvePath(file, workingDirectory: folder)
        guard App.supportedExportExtensions.contains(url.pathExtension.lowercased()) else {
            throw problem("pictures cannot be saved as '\(url.pathExtension)'")
        }
        steps.append(.export(url))
    }

    mutating func addVariable(_ arguments: [String]) throws {
        guard arguments.count >= 2 else { throw problem("'set' needs a name and a value") }
        let name = arguments[0]
        if name == "myParam(BACKGROUND)" {
            let parts = arguments[1].split(whereSeparator: \.isWhitespace).map(String.init)
            let values = try parts.indices.map { try number(parts, $0) }
            guard (3...4).contains(values.count), values.allSatisfy({ (0...1).contains($0) }) else {
                throw problem("a color needs three numbers from 0 to 1")
            }
            chosenBackground = "#" + values.prefix(3).map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
        } else if name.hasPrefix("myParam(") {
            skipped.append("\(name) (line \(line))")
        } else if try !addOldSetting(arguments) {
            throw problem("the variable '\(name)' is not supported")
        }
    }

    /// Up to version 1.2.18 the app saved these files with settings that XCrySDen does not know.
    mutating func addOldSetting(_ arguments: [String]) throws -> Bool {
        let value = arguments[arguments.count - 1]
        switch arguments.dropLast().joined(separator: " ") {
        case "azimuth":
            let angle = Float(try number([value], 0))
            change { $0.lighting.azimuth = angle }
        case "elevation":
            let angle = Float(try number([value], 0))
            change { $0.lighting.elevation = angle }
        case "zoom":
            let zoom = Float(try number([value], 0))
            guard zoom > 0 else { throw problem("the zoom is out of range") }
            change { $0.camera.distance = 20 / zoom }
        case "background top": change { $0.background = value }
        case "background bottom": change { $0.backgroundBottom = value }
        case "display cell":
            let on = value == "1"
            change { $0.showCellFrame = on }
        case "display bonds":
            let on = value == "1"
            change { $0.showStructure = on }
        case "atom_scale":
            let scale = Float(try number([value], 0))
            guard scale > 0 else { throw problem("the atom scale is out of range") }
            change { $0.atomScale = scale }
        default: return false
        }
        return true
    }

    // MARK: Arguments

    func word(_ arguments: [String], _ index: Int) throws -> String {
        guard arguments.indices.contains(index) else { throw problem("an argument is missing") }
        return arguments[index].lowercased()
    }

    func isOn(_ arguments: [String]) throws -> Bool {
        switch try word(arguments, 0) {
        case "on", "yes", "1": return true
        case "off", "no", "0": return false
        case let other: throw problem("'\(other)' is neither on nor off")
        }
    }

    func number(_ arguments: [String], _ index: Int) throws -> Double {
        guard let value = Double(try word(arguments, index)), value.isFinite else {
            throw problem("'\(arguments[index])' is not a number")
        }
        return value
    }

    func integer(_ arguments: [String], _ index: Int) throws -> Int {
        guard let value = Int(try word(arguments, index)) else { throw problem("'\(arguments[index])' is not a whole number") }
        return value
    }

    /// How often a step is repeated, once if that is not given.
    func count(_ arguments: [String], _ index: Int) throws -> Int {
        guard arguments.count > index else { return 1 }
        let value = try integer(arguments, index)
        guard (0...10_000).contains(value) else { throw problem("a step can be repeated up to 10,000 times") }
        return value
    }

    func validated(_ width: Int, _ height: Int) throws -> CGSize {
        let size = CGSize(width: width, height: height)
        guard (try? App.validatedExportSize(size)) != nil else { throw problem("the size \(width) × \(height) is not possible") }
        return size
    }
}

private extension Scene {
    mutating func fitCamera(rotation: simd_quatf) {
        camera = xcrysdenCamera(perspective: camera.perspective)
        camera.rotation = rotation
    }

    /// The first view in XCrySDen, from which the zoom of a script counts. It leaves more room
    /// than ours, for spheres of the full size, and does not depend on the display mode.
    func xcrysdenCamera(perspective: Bool) -> Camera {
        var frame = self
        (frame.displayMode, frame.atomScale, frame.showCellFrame, frame.showStructure) = (.ballStick, 0, true, true)
        var camera = frame.defaultCamera(perspective: perspective)
        let largest = Set(atoms.map(\.atomicNumber)).map { AtomSchemeMetrics.elementCovalentRadius(z: $0, overrides: [:]) }.max()
        camera.fit(radius: frame.framingSphere().radius + 2 * (largest ?? 0))
        return camera
    }
}

// MARK: - Writing

extension XcrysdenScript {
    /// The commands that show the scene in XCrySDen as it is seen now, as far as XCrySDen can.
    static func text(for scene: Scene, camera: Camera, file: URL?, format: ParseFormat?) -> String {
        var lines = ["# Saved by mcrysden. Run it with: xcrysden --script FILE", ""]
        let formats: [ParseFormat: String] = [
            .xsf: "--xsf", .axsf: "--xsf", .xyz: "--xyz", .pdb: "--pdb", .bxsf: "--bxsf", .pwi: "--pwi", .pwo: "--pwo",
            .crystal: "--crystal_inp", .struct_: "--wien_struct", .gzmat: "--gzmat", .cube: "--cube"
        ]
        if let file, let option = (format ?? ParseFormat.from(url: file)).flatMap({ formats[$0] }) {
            lines.append("scripting::open \(option) \(TclReader.quoted(file.path))")
        } else {
            lines.append("# XCrySDen cannot open the file of this structure. Open it in another format first.")
        }
        let cells = scene.superCell
        if cells != SuperCell() { lines.append("scripting::buildCrystal \(cells.n1) \(cells.n2) \(cells.n3)") }

        let color = ColorUtil.hexColor(scene.background) ?? SIMD3(repeating: 0)
        lines.append("set myParam(BACKGROUND) {\(number(color.x)) \(number(color.y)) \(number(color.z))}")
        lines.append("scripting::load_myParam")
        lines += displayLines(for: scene)
        if camera.perspective { lines.append("scripting::display on perspective") }

        let angles = screenAngles(of: camera.rotation.inverse)
        for (axis, degrees) in [("x", -angles.x), ("y", angles.y), ("z", angles.z)] where abs(degrees) > 0.005 {
            lines.append("scripting::rotate \(axis) \(number(degrees))")
        }
        let zoom = scene.xcrysdenCamera(perspective: camera.perspective).distance / camera.distance
        if zoom.isFinite, abs(zoom - 1) > 0.005 { lines.append("scripting::zoom \(number(zoom - 1))") }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func displayLines(for scene: Scene) -> [String] {
        let mode: String
        switch scene.displayMode {
        case .ballStick, .polyhedral: mode = "3D BallStick"
        case .spaceFill: mode = "3D SpaceFill"
        case .wireFrame: mode = "3D Stick"
        case .line2D: mode = "2D WireFrame"
        case .point2D: mode = "2D PointLine"
        case .ballStick2D: mode = "2D BallStick-1"
        }
        var lines = ["scripting::lighting \(mode.hasPrefix("3D") ? "On" : "Off")", "scripting::displayMode\(mode)"]
        var parts = [("coordinate-system", scene.showAxes), ("atomic-labels", scene.showLabels),
                     ("unicolor-bonds", scene.unicolorBonds), ("forces", scene.showForces && scene.forceSet != nil)]
        if scene.isCrystal { parts.append(("crystal-cells", scene.showCellFrame)) }
        lines += parts.map { "scripting::display \($0.1 ? "on" : "off") \($0.0)" }
        if scene.isCrystal {
            lines.append("scripting::display as crystal-cells \(scene.cellRodsEnabled ? "rods" : "lines")")
            lines.append("scripting::display as cell-unit \(scene.repetitionMode == .unitCell ? "cell" : "asym")")
        }
        return lines
    }

    private static func number(_ value: Float) -> String {
        // "%f" has a point also where the Mac writes a comma.
        String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), Double(value))
    }

    /// Angles in degrees of turns about x, then y, then z that together make `rotation`.
    private static func screenAngles(of rotation: simd_quatf) -> SIMD3<Float> {
        let m = simd_double3x3(simd_quatd(ix: Double(rotation.imag.x), iy: Double(rotation.imag.y),
                                          iz: Double(rotation.imag.z), r: Double(rotation.real)).normalized)
        let y = asin(min(max(-m[0][2], -1), 1))
        // Looking along the turned x axis, x and z turn about the same line. Leave it all to x.
        let isLevel = abs(cos(y)) > 1e-4
        let x = isLevel ? atan2(m[1][2], m[2][2]) : atan2(-m[2][1], m[1][1])
        let z = isLevel ? atan2(m[0][1], m[0][0]) : 0
        return SIMD3<Float>(SIMD3(x, y, z) * 180 / .pi)
    }
}
