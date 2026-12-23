import Foundation
import simd

import MolEnvParse

enum ParseError: Error, CustomStringConvertible {
    case parse(path: String, line: Int, reason: String)
    case io(path: String, reason: String)
    var description: String {
        switch self {
        case .parse(let p, let line, let r): return line > 0 ? "\(p):\(line): \(r)" : "\(p): \(r)"
        case .io(let p, let r): return "\(p): \(r)"
        }
    }

    /// The description without the path, for text that names the file elsewhere.
    var reason: String {
        switch self {
        case .parse(_, let line, let reason): return line > 0 ? "line \(line): \(reason)" : reason
        case .io(_, let reason): return reason
        }
    }
}

/// Decompress a gzip file without loading a C parser with compressed bytes.
/// Read stdout before waiting so large files cannot deadlock on a full pipe.
internal func gunzipData(_ url: URL) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
    process.arguments = ["-c", url.path]
    let output = Pipe()
    process.standardOutput = output
    do {
        try process.run()
    } catch {
        throw ParseError.io(path: url.path, reason: "could not launch gunzip: \(error)")
    }
    var total = 0
    let limit = 200 * 1024 * 1024
    var data = Data()
    func finish() {
        process.terminate()
        process.waitUntilExit()
        try? output.fileHandleForReading.close()
    }
    var capped = false
    while true {
        let bytes = output.fileHandleForReading.availableData
        if bytes.isEmpty { break }
        total += bytes.count
        if total > limit {
            capped = true
            finish()
            throw ParseError.io(path: url.path, reason: "decompressed data exceeds 200 MB limit")
        }
        data.append(bytes)
    }
    finish()
    guard !capped, process.terminationStatus == 0 else {
        throw ParseError.io(path: url.path, reason: "gunzip failed (exit \(process.terminationStatus))")
    }
    return data
}

/// Fail-closed size validation used by every parser entry point, including the
/// frame-indexed overload and frame counting. The previous cap lived only in
/// the single-frame `load`, so the GUI scrubber, animation export, and `--frame`
/// could feed an arbitrarily large AXSF file directly to the C parser.
internal func validateInputSize(_ url: URL, cap: Int = 200 * 1024 * 1024) throws {
    let attributes: [FileAttributeKey: Any]
    do {
        attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    } catch {
        throw ParseError.io(path: url.path, reason: "could not inspect file size: \(error.localizedDescription)")
    }
    guard let number = attributes[.size] as? NSNumber else {
        throw ParseError.io(path: url.path, reason: "could not determine file size")
    }
    let fileSize = number.int64Value
    if fileSize < 0 {
        throw ParseError.io(path: url.path, reason: "invalid negative file size \(fileSize)")
    }
    if fileSize > Int64(cap) {
        throw ParseError.io(path: url.path, reason: "file size \(fileSize) exceeds \(cap) byte limit")
    }
}

/// Read a text file with a size cap, mirroring gunzipData's 200 MB bound.
/// Pre-checks the on-disk size, then reads through FileHandle so a malformed
/// file cannot allocate unbounded memory before the cap is detected. Read
/// errors are surfaced instead of being mistaken for EOF.
internal func readCappedText(_ url: URL, cap: Int = 200 * 1024 * 1024) throws -> String {
    try validateInputSize(url, cap: cap)
    guard let handle = try? FileHandle(forReadingFrom: url) else {
        throw ParseError.io(path: url.path, reason: "could not open file for reading")
    }
    defer { try? handle.close() }
    var data = Data()
    while true {
        let chunk: Data
        do {
            guard let read = try handle.read(upToCount: 1 << 20), read.isEmpty == false else { break }
            chunk = read
        } catch {
            throw ParseError.io(path: url.path, reason: "read failed: \(error.localizedDescription)")
        }
        data.append(chunk)
        if data.count > cap {
            throw ParseError.io(path: url.path, reason: "file exceeds \(cap) byte limit")
        }
    }
    return decodeText(data)
}

/// Reads the part of an animated file that belongs to one frame.
internal func readText(_ url: URL, of frame: MolEnvFrame) throws -> String {
    do {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(max(0, frame.offset)))
        let length = Int(max(0, frame.end - frame.offset))
        return decodeText(try handle.read(upToCount: length) ?? Data())
    } catch {
        throw ParseError.io(path: url.path, reason: "read failed: \(error.localizedDescription)")
    }
}

/// A stray byte in a comment must not keep the numbers from being read, so invalid
/// UTF-8 is replaced. The parsers split lines at "\n": other line ends become that.
private func decodeText(_ data: Data) -> String {
    let text = String(decoding: data, as: UTF8.self)
    let carriageReturn: Int32 = 13
    let hasReturns = data.withUnsafeBytes { bytes in
        bytes.count > 0 && memchr(bytes.baseAddress, carriageReturn, bytes.count) != nil
    }
    guard hasReturns else { return text }
    return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
}

/// Whether the loaded atom list is sufficient for a truthful space-group
/// analysis. The C parser records per-file completeness (complete, asymmetric
/// unit, or unknown) in `MolEnvScene.symmetry_completeness`; CIF files may
/// report any of the three. CRYSCAL files commonly contain only an asymmetric
/// unit; numeric and unambiguous symbolic cubic CRYSTAL groups are expanded
/// during loading, while the remaining CRYSCAL scopes stay incomplete.
enum SymmetryInputCompleteness: Equatable {
    case complete
    case asymmetricUnit
    case unknown

    var symmetryUnavailableReason: String {
        switch self {
        case .complete:
            return ""
        case .asymmetricUnit:
            return "symmetry unavailable: the file contains an asymmetric unit; operation expansion is deferred"
        case .unknown:
            return "symmetry unavailable: the file's symmetry-input completeness is unknown"
        }
    }

    /// Map the C `symmetry_completeness` field (0 = complete, 1 = asymmetric
    /// unit, 2 = unknown) to the Swift enum, defaulting unexpected values to
    /// `.unknown` so completeness is never falsely claimed.
    static func fromC(_ raw: Int32) -> SymmetryInputCompleteness {
        switch raw {
        case 0: return .complete
        case 1: return .asymmetricUnit
        case 2: return .unknown
        default: return .unknown
        }
    }
}

struct LoadedScene {
    var atoms: [Atom] = []
    var bonds: [Bond] = []
    /// Why there are no bonds, as a sentence for the user; nil after a complete search.
    var bondProblem: String?
    /// What the user should know about parts of the file that are missing or not shown,
    /// as sentences.
    var notices: [String] = []
    var cell: Cell?
    var isCrystal: Bool = false
    var periodicDim: Int = 3
    var title: String = ""
    var scalarField: ScalarField?
    var fermiSurface: FermiSurface?
    var bandStructure: BandStructure?
    var densityOfStates: DensityOfStates?
    var forceSet: ForceSet?
    var grid2D: Grid2D?
    var multiOrbitalFields: [ScalarField] = []
    var symmetryInputCompleteness: SymmetryInputCompleteness = .complete

    /// Every format gets its bonds here, whichever parser read it.
    mutating func findBonds() {
        let search = Scene.findBonds(atoms, cell: cell, isCrystal: isCrystal,
                                     periodicDim: periodicDim, factor: Scene.defaultBondFactor)
        bonds = search.bonds
        bondProblem = search.problem
    }
}

enum Parser {
    /// Loads a structure file. The reader follows from the file name unless
    /// `format` names one.
    ///
    /// Frames of an animated file count from 0. A negative `frameIndex` means
    /// that no frame was asked for and shows the first one. Formats with a single
    /// structure ignore the index.
    static func load(_ url: URL, as format: ParseFormat? = nil, frameIndex: Int = -1,
                     computeMeshDOS: Bool = false) throws -> LoadedScene {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ParseError.io(path: url.path, reason: "file not found")
        }
        // The C parsers have no limit of their own.
        try validateInputSize(url)
        guard let format = format ?? ParseFormat.from(url: url) else {
            throw ParseError.io(path: url.path, reason: "unknown extension \(url.pathExtension)")
        }
        var loaded = try read(url, as: format, frameIndex: frameIndex, computeMeshDOS: computeMeshDOS)
        loaded.findBonds()
        return loaded
    }

    /// Loads one frame of an animated file.
    static func load(_ url: URL, frameIndex: Int, as format: ParseFormat?,
                     computeMeshDOS: Bool = false) throws -> LoadedScene {
        try load(url, as: format, frameIndex: frameIndex, computeMeshDOS: computeMeshDOS)
    }

    /// Number of animation frames: steps of an AXSF file, ionic steps of a QE
    /// output, optimization cycles of an ORCA output. 0 for every other file, and
    /// for one that cannot be read; loading it reports the reason.
    static func frameCount(_ url: URL, as format: ParseFormat? = nil) -> Int {
        guard (try? validateInputSize(url)) != nil,
              let format = format ?? ParseFormat.from(url: url),
              let list = try? FrameList(url, as: format) else { return 0 }
        return list.frames.count
    }

    /// Reads everything but the bonds.
    private static func read(_ url: URL, as format: ParseFormat, frameIndex: Int,
                             computeMeshDOS: Bool) throws -> LoadedScene {
        let frame = max(0, frameIndex)
        switch format {
        case .xsf:
            return try loadXSF(url, frameIndex: frameIndex)
        case .axsf, .orca, .pwo:
            return try loadFrame(url, as: format, frame, computeMeshDOS: computeMeshDOS)
        case .xyz:
            return try readWithC(url, parse_xyz)
        case .pdb:
            return try readWithC(url, parse_pdb)
        case .pwi:
            return try parseText(url, QEInput.parse)
        case .cif:
            return try readWithC(url, parse_cif)
        case .poscar:
            return try readWithC(url, parse_poscar)
        case .bands:
            return try loadBands(url, computeMeshDOS: computeMeshDOS)
        case .cube:
            return try loadCube(url)
        case .bxsf:
            return try loadBXSF(url)
        case .struct_:
            return try loadWIEN2kStruct(url)
        case .crystal:
            return try loadCRYSCALr1(url)
        case .fhi:
            return try loadFHIaims(url)
        case .gzmat:
            return try loadZMatrix(url)
        case .dos, .crystalDOS, .crystalBand:
            return try loadCurves(url, as: format)
        }
    }

    /// Loads one frame of an animated file.
    private static func loadFrame(_ url: URL, as format: ParseFormat, _ frame: Int,
                                  computeMeshDOS: Bool) throws -> LoadedScene {
        guard let list = try FrameList(url, as: format) else {
            throw ParseError.io(path: url.path, reason: "the format has no frames")
        }
        // `.out` is ambiguous: QE's bands.x writes one with bands only.
        if format == .pwo, list.frames.isEmpty {
            guard list.hasBands else {
                throw ParseError.parse(path: url.path, line: 0, reason: "there is no complete list of atoms and no "
                    + "band energies, so it is no output of Quantum ESPRESSO's pw.x")
            }
            return try loadBands(url, computeMeshDOS: computeMeshDOS)
        }
        var loaded = try list.read(frame, bands: try list.bands())
        if computeMeshDOS { try addMeshDOS(to: &loaded, url: url) }
        return loaded
    }

    /// Loads an XSF file, which may be compressed or hold an animation.
    private static func loadXSF(_ url: URL, frameIndex: Int) throws -> LoadedScene {
        // The C parser opens the file itself and cannot read compressed bytes.
        if url.pathExtension.lowercased() == "gz" {
            let temporary = FileManager.default.temporaryDirectory
                .appendingPathComponent("mcrysden-\(UUID().uuidString).xsf")
            try gunzipData(url).write(to: temporary, options: .atomic)
            defer { try? FileManager.default.removeItem(at: temporary) }
            return try loadXSF(temporary, frameIndex: frameIndex)
        }
        if frameIndex >= 0, let list = try FrameList(url, as: .xsf), !list.frames.isEmpty {
            return try list.read(frameIndex, bands: nil)
        }
        return try readWithC(url, parse_xsf)
    }

    /// Gaussian Z-matrix: internal coordinates of a molecule.
    private static func loadZMatrix(_ url: URL) throws -> LoadedScene {
        guard let atoms = GZMatrixParser.parse(try readCappedText(url)), !atoms.isEmpty else {
            throw ParseError.parse(path: url.path, line: 0,
                                   reason: GZMatrixError.get() ?? "invalid Gaussian Z-matrix")
        }
        var out = LoadedScene()
        out.title = url.lastPathComponent
        out.atoms = atoms
        out.periodicDim = 0
        return out
    }

    /// Band and density-of-states tables. They have no structure and fill a plot.
    private static func loadCurves(_ url: URL, as format: ParseFormat) throws -> LoadedScene {
        let text = try readCappedText(url)
        var out = LoadedScene()
        out.title = url.lastPathComponent
        let kind: String
        switch format {
        case .crystalBand:
            out.bandStructure = CrystalBandParser.parse(text)
            kind = "CRYSTAL band file"
        case .crystalDOS:
            out.densityOfStates = CrystalDOSParser.parse(text)
            kind = "CRYSTAL DOS file"
        default:
            out.densityOfStates = DOSParser.parse(text, sourceName: url.lastPathComponent)
            kind = "DOS data"
        }
        guard out.bandStructure != nil || out.densityOfStates != nil else {
            throw ParseError.parse(path: url.path, line: 0, reason: "invalid \(kind)")
        }
        return out
    }

    /// Runs a C parser on a file and copies its result into Swift values.
    static func readWithC(_ url: URL,
                          _ parse: (UnsafePointer<CChar>) -> UnsafeMutablePointer<MolEnvScene>?
    ) throws -> LoadedScene {
        guard let scene = url.path.withCString(parse) else {
            throw lastCError(for: url) ?? .io(path: url.path, reason: "the file cannot be read")
        }
        defer { molenv_scene_free(scene) }
        return copyOut(scene.pointee)
    }

    /// The error a C parser has just recorded, as "path:line: reason" or "path: reason".
    /// nil when it recorded none.
    static func lastCError(for url: URL) -> ParseError? {
        var reason = String(cString: molenv_last_error())
        guard !reason.isEmpty else { return nil }
        var line = 0
        if reason.hasPrefix(url.path + ":") {
            reason.removeFirst(url.path.count + 1)
            let parts = reason.split(separator: ":", maxSplits: 1)
            if parts.count == 2, let number = Int(parts[0]) {
                line = number
                reason = String(parts[1])
            }
        }
        return .parse(path: url.path, line: line, reason: reason.trimmingCharacters(in: .whitespaces))
    }
}

// Element-symbol helper used by the cube + WIEN2k readers. Delegates to the
// full ElementTable (Z=0..118, pure data — no renderer dependency) so heavy
// elements resolve correctly. Fallbacks match prior behavior: unknown symbol
// -> 0 (Table.z), out-of-range Z -> "\(z)" (Table.id).
enum Table {
    static func id(_ z: Int) -> String {
        guard z >= 1, z <= 118 else { return "\(z)" }
        return ElementTable.symbol(z)
    }
    /// Parse an element symbol to atomic number; returns 0 if unknown.
    static func z(_ s: String) -> Int {
        return ElementTable.atomicNumber(s)
    }
}
