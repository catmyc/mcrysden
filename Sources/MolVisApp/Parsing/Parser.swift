import Foundation
import simd

import MolEnvParse

enum ParseError: Error, CustomStringConvertible {
    case parse(path: String, line: Int, reason: String)
    case io(path: String, reason: String)
    var description: String {
        switch self {
        case .parse(let p, let line, let r): return "\(p):\(line): \(r)"
        case .io(let p, let r): return "\(p): \(r)"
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
            guard let read = try handle.read(upToCount: 8192), read.isEmpty == false else { break }
            chunk = read
        } catch {
            throw ParseError.io(path: url.path, reason: "read failed: \(error.localizedDescription)")
        }
        data.append(chunk)
        if data.count > cap {
            throw ParseError.io(path: url.path, reason: "file exceeds \(cap) byte limit")
        }
    }
    guard let text = String(data: data, encoding: .utf8) else {
        throw ParseError.io(path: url.path, reason: "file is not valid UTF-8")
    }
    return text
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
}

enum Parser {
    /// Load a structure file. When `format` is nil, the parser is chosen from
    /// the URL's path extension; otherwise the forced format wins.
    /// Load a structure file, optionally forcing the parser format AND/OR a
    /// specific animation frame. A negative `frameIndex` means "no frame was
    /// explicitly requested" (the default-open path): for the animated formats
    /// the single-frame path is used (ORCA shows its final geometry, AXSF/pwo show
    /// cycle 0). A non-negative index ( INCLUDING zero) means a specific cycle was
    /// requested via --frame N and is always routed through the indexed loader, so
    /// --frame 0 returns the first cycle rather than ORCA's final geometry. This is
    /// what lets the open view, the scrubber and --frame N agree on frame N.
    static func load(_ url: URL, as format: ParseFormat? = nil, frameIndex: Int = -1,
                      computeMeshDOS: Bool = false) throws -> LoadedScene {
        if frameIndex >= 0 {
            // An explicit frame was requested -- honor the forced format too (e.g. a
            // renamed .pwo passed as --pwo --frame 1) and route to the per-format
            // frame loader (only orca/pwo/axsf are multi-frame; for anything else the
            // index is simply ignored by the single-frame path below).
            let effective = format ?? ParseFormat.from(url: url)
            switch effective {
            case .orca, .pwo, .axsf:
                return try load(url, frameIndex: frameIndex, as: format, computeMeshDOS: computeMeshDOS)
            default:
                break   // non-animated format: fall through to the single-frame path
            }
        }
        return try load(url, as: format, computeMeshDOS: computeMeshDOS)
    }

    static func load(_ url: URL, as format: ParseFormat? = nil, computeMeshDOS: Bool = false) throws -> LoadedScene {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ParseError.io(path: url.path, reason: "file not found")
        }
        // Uniform 200 MB size cap at the load entry: the C-backed formats are
        // dispatched to C parsers with no size cap, so reject oversized files
        // here before any parser runs. Mirrors readCappedText's bound (the gzip
        // XSF path also caps via gunzipData; redundant-but-harmless there).
        try validateInputSize(url)
        let effective = format ?? ParseFormat.from(url: url)
        guard let effective else {
            throw ParseError.io(path: url.path, reason: "unknown extension \(url.pathExtension)")
        }
        // The C XSF parser uses fopen and cannot consume gzip bytes directly.
        // Decompress to a short-lived file, then use the normal bridge so all
        // structure and DATAGRID copying still follows one path.
        if effective == .xsf, url.pathExtension.lowercased() == "gz" {
            let temporary = FileManager.default.temporaryDirectory
                .appendingPathComponent("mcrysden-\(UUID().uuidString).xsf")
            try gunzipData(url).write(to: temporary, options: .atomic)
            defer { try? FileManager.default.removeItem(at: temporary) }
            return try load(temporary, as: .xsf)
        }
        // Gaussian cube is a pure-text volumetric format parsed entirely in Swift
        // (it produces atoms + a scalarField but no C MolEnvScene).
        if effective == .cube {
            return try loadCube(url)
        }
        // Fermi-surface BXSF: parsed in Swift into bands (a FermiSurface) that
        // Renderer surfaces is the Fermi level — no C MolEnvScene needed.
        if effective == .bxsf {
            return try loadBXSF(url)
        }
        // WIEN2k .struct: a crystal structure in WIEN2k's own text layout — parsed
        // in Swift (XCrySDen shells to an external struct2xsf for this format).
        if effective == .struct_ {
            return try loadWIEN2kStruct(url)
        }
        // CRYSCAL .r1: XCrySDe's own crystal/molecule/slab input — parsed in Swift.
        if effective == .crystal {
            return try loadCRYSCALr1(url)
        }
        // Orca .out geometry-optimization log: parsed in Swift. Each optimization
        // cycle is a CARTESIAN COORDINATES (ANGSTROEM) block => multi-frame. The
        // indexed loader (reached via load(_:frameIndex:)) honors an explicit cycle;
        // the default-open path shows the first cycle, matching AXSF/pwo so the
        // scrubber (which starts at frame 0) and the open view agree on frame N.
        if effective == .orca {
            return try loadOrca(url, frameIndex: 0)
        }
        // FHI-aims coord.out: a structure file (lattice vectors + species blocks)
        // parsed in Swift (XCrySDen shells to an external fhi_coord2xcr for this).
        if effective == .fhi {
            return try loadFHIaims(url)
        }
        // QE PWscf band structure: parsed in Swift into a BandStructure for the
        // 2D Grapher. A uniform mesh's total DOS is reconstructed only when
        // explicitly requested (`computeMeshDOS`, i.e. the --dos CLI flag).
        if effective == .bands {
            return try loadBands(url, computeMeshDOS: computeMeshDOS)
        }
        // Total/projected DOS text is parsed in Swift and displayed by the DOS
        // grapher; it intentionally carries no atom or cell geometry.
        if effective == .dos {
            let text = try readCappedText(url)
            guard let densityOfStates = DOSParser.parse(text, sourceName: url.lastPathComponent) else {
                throw ParseError.parse(path: url.path, line: 0, reason: "invalid DOS data")
            }
            var out = LoadedScene()
            out.title = url.lastPathComponent
            out.densityOfStates = densityOfStates
            return out
        }
        // Gaussian Z-matrix (.gzmat): internal coordinates (bonds/angles/
        // dihedrals) converted to Cartesian by GZMatrixParser. Molecule only —
        // no cell, no periodicity.
        if effective == .gzmat {
            let text = try readCappedText(url)
            guard let atoms = GZMatrixParser.parse(text), !atoms.isEmpty else {
                let detail = GZMatrixError.get() ?? "invalid Gaussian Z-matrix"
                throw ParseError.parse(path: url.path, line: 0, reason: detail)
            }
            var out = LoadedScene()
            out.title = url.lastPathComponent
            out.atoms = atoms
            out.isCrystal = false
            out.periodicDim = 0
            return out
        }
        // CRYSTAL band-structure properties file (BAND, historically fort.9):
        // parsed in Swift into a BandStructure for the 2D grapher.
        if effective == .crystalBand {
            let text = try readCappedText(url)
            guard let bands = CrystalBandParser.parse(text) else {
                throw ParseError.parse(path: url.path, line: 0, reason: "invalid CRYSTAL band file")
            }
            var out = LoadedScene()
            out.title = url.lastPathComponent
            out.bandStructure = bands
            return out
        }
        // CRYSTAL DOS properties file (DOSS, historically fort.8): energy grid +
        // total/projected DOS tables, rendered by the DOS grapher.
        if effective == .crystalDOS {
            let text = try readCappedText(url)
            guard let dos = CrystalDOSParser.parse(text) else {
                throw ParseError.parse(path: url.path, line: 0, reason: "invalid CRYSTAL DOS file")
            }
            var out = LoadedScene()
            out.title = url.lastPathComponent
            out.densityOfStates = dos
            return out
        }
        // QE PWscf output (.pwo): structure (atoms/cell) via the C parser, plus
        // forces/energy/stress parsed in Swift from the raw text and attached to
        // the scene. Forces correspond to the final SCF iteration (the one the
        // user sees). Without this the .pwo path would return forces nowhere.
        if effective == .pwo {
            do {
                return try loadPWO(url, frameIndex: 0, computeMeshDOS: computeMeshDOS)
            } catch let error as ParseError {
                // QE `bands.x` commonly writes a band-only `.out` with no
                // ATOMIC_POSITIONS block. `.out` is intentionally routed to
                // PWO first because it is ambiguous; recover that specific
                // case through the Swift band/DOS reader without masking other
                // structural parse failures.
                if case .parse(_, _, let reason) = error,
                   reason.contains("no (target) ATOMIC_POSITIONS found") {
                    return try loadBands(url, computeMeshDOS: computeMeshDOS)
                }
                throw error
            }
        }
        let cPath = url.path.cString(using: .utf8)!
        let scene: UnsafeMutablePointer<MolEnvScene>?
        switch effective {
        case .xsf: scene = parse_xsf(cPath)
        case .xyz: scene = parse_xyz(cPath)
        case .pdb: scene = parse_pdb(cPath)
        case .axsf: scene = parse_axsf(cPath, 0)
        case .pwi: scene = parse_pwi(cPath)
        case .pwo: scene = parse_pwo(cPath, 0)
        case .cif: scene = parse_cif(cPath)
        case .poscar: scene = parse_poscar(cPath)
        case .cube: scene = nil   // Gaussian cube is parsed in Swift (see loadCube)
        case .bxsf: scene = nil   // Fermi-surface BXSF is parsed in Swift (see loadBXSF)
        case .struct_: scene = nil   // WIEN2k .struct is parsed in Swift (see loadWIEN2kStruct)
        case .crystal: scene = nil   // CRYSCAL .r1 is parsed in Swift (see loadCRYSCALr1)
        case .orca: scene = nil   // Orca .out is parsed in Swift (see loadOrca)
        case .fhi: scene = nil   // FHI-aims coord.out is parsed in Swift (see loadFHIaims)
        case .bands: scene = nil   // QE bands are parsed in Swift (see loadBands)
        case .dos: scene = nil     // DOS is parsed in Swift above
        case .gzmat: scene = nil   // Z-matrix is parsed in Swift (see GZMatrixParser)
        case .crystalBand: scene = nil   // CRYSTAL band is parsed in Swift
        case .crystalDOS: scene = nil    // CRYSTAL DOS is parsed in Swift
        }
        guard let scene else {
            let msg = String(cString: molenv_last_error())
            // "path:line: reason" (line may be 0, written as "path: reason").
            // Locate the last "<digits>:" group before the reason.
            var path = url.path, line = 0, reason = msg
            if let match = msg.range(of: #"^(.+):(\d+):\s?(.*)$"#, options: .regularExpression) {
                let body = String(msg[match])
                let parts = body.components(separatedBy: ":")
                if parts.count >= 3, let n = Int(parts[parts.count-2]) {
                    path = parts[0..<parts.count-2].joined(separator: ":")
                    line = n
                    reason = parts[parts.count-1].trimmingCharacters(in: .whitespaces)
                }
            }
            throw ParseError.parse(path: path, line: line, reason: reason)
        }
        defer { molenv_scene_free(scene) }
        return copyOut(scene.pointee)
    }

    /// Number of animation frames in an animated file: ANIMSTEPS for AXSF, or
    /// ATOMIC_POSITIONS-block count for QE .pwo output. 0 for any single-frame
    /// / non-animated / unreadable file. Lets the GUI decide whether to show
    /// the playback controls at all. `format` forces the parser when the
    /// extension is ambiguous or was renamed.
    static func frameCount(_ url: URL, as format: ParseFormat? = nil) -> Int {
        // Non-throwing API: treat an oversized or unreadable file as "not
        // animated" here. The actual load path calls validateInputSize again and
        // reports the precise error.
        guard (try? validateInputSize(url)) != nil else { return 0 }
        let cPath = url.path.cString(using: .utf8)!
        let effective = format ?? ParseFormat.from(url: url)
        switch effective {
        case .pwo: return Int(molenv_pwo_frame_count(cPath))
        case .orca: return orcaCycleCount(url)
        case .bands, .dos, .gzmat, .struct_, .crystal, .crystalBand, .crystalDOS:
            return 0
        default: return Int(molenv_axsf_frame_count(cPath))
        }
    }

    static func load(_ url: URL, frameIndex: Int, as format: ParseFormat? = nil,
                      computeMeshDOS: Bool = false) throws -> LoadedScene {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ParseError.io(path: url.path, reason: "file not found")
        }
        try validateInputSize(url)
        let cPath = url.path.cString(using: .utf8)!
        // Choose the per-format frame loader honoring a forced format. AXSF is
        // the original animated format; QE .pwo output adds ionic steps as
        // frames via parse_pwo.
        let effective = format ?? ParseFormat.from(url: url)
        // Orca is parsed in Swift (its own multi-frame path) — route it before
        // the C parsers so frameIndex reaches loadOrca.
        if effective == .orca {
            return try loadOrca(url, frameIndex: frameIndex)
        }
        // QE .pwo: structure via C, forces/energy/stress in Swift. Routed here
        // (before the C switch) so frameIndex reaches loadPWO for animated output.
        if effective == .pwo {
            return try loadPWO(url, frameIndex: frameIndex, computeMeshDOS: computeMeshDOS)
        }
        let scene: UnsafeMutablePointer<MolEnvScene>?
        switch effective {
        case .pwo: scene = parse_pwo(cPath, Int32(frameIndex))
        case .axsf: scene = parse_axsf(cPath, Int32(frameIndex))
        default: scene = parse_axsf(cPath, Int32(frameIndex))
        }
        guard let scene else {
            let msg = String(cString: molenv_last_error())
            var path = url.path, line = 0, reason = msg
            if let match = msg.range(of: #"^(.+):(\d+):\s?(.*)$"#, options: .regularExpression) {
                let body = String(msg[match]); let parts = body.components(separatedBy: ":")
                if parts.count >= 3, let n = Int(parts[parts.count-2]) {
                    path = parts[0..<parts.count-2].joined(separator: ":"); line = n
                    reason = parts[parts.count-1].trimmingCharacters(in: .whitespaces)
                }
            }
            throw ParseError.parse(path: path, line: line, reason: reason)
        }
        defer { molenv_scene_free(scene) }
        return copyOut(scene.pointee)
    }
}

// MARK: - CRYSCAL slab construction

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
