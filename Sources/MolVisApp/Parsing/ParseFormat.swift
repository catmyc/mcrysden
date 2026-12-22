import Foundation

/// A parser format that can be forced via a CLI flag (`--xsf`, `--pdb`, ...).
/// When omitted, `Parser.load` falls back to the file extension.
enum ParseFormat: Equatable {
    case xsf, axsf, xyz, pdb, pwi, pwo, cif, poscar, cube, bxsf, struct_, crystal, orca, fhi, bands, dos, gzmat, crystalBand, crystalDOS
    /// Map a lowercased path extension to a format. Returns nil if unknown.
    init?(ext: String) {
        switch ext.lowercased() {
        case "xsf": self = .xsf
        case "axsf": self = .axsf
        case "xyz": self = .xyz
        case "pdb": self = .pdb
        case "pwi", "in", "inp": self = .pwi
        // NOTE (.out collision): `.out` maps to QE's .pwo — XCrySDen's own convention,
        // and QE output commonly uses .out. Orca/FHI output (which also use .out) are
        // reachable via their dedicated .orca/.fhi extensions and the --orca/--fhi
        // flags. Removing `.out`->.pwo would break legitimate QE .out files, so the
        // collision is accepted; a user with an Orca/FHI .out must rename or use the flag.
        case "pwo", "out": self = .pwo
        case "cif": self = .cif
        case "poscar", "contcar", "vasp": self = .poscar
        case "cube", "g98": self = .cube
        case "bxsf": self = .bxsf
        case "struct": self = .struct_
        case "r1": self = .crystal
        case "orca": self = .orca
        case "fhi", "coord": self = .fhi
        case "bands": self = .bands
        case "dos", "pdos", "pdos_tot": self = .dos
        case "gzmat", "zmat": self = .gzmat
        case "band", "fort9": self = .crystalBand
        case "doss", "fort8": self = .crystalDOS
        default: return nil
        }
    }

    /// Resolve a format from a URL, peeling a trailing `.gz` layer so gzip-wrapped
    /// formats (`.bxsf.gz`) dispatch to their own parser. `pathExtension` alone would
    /// yield only `gz`; when it is, we look one layer deeper at the stem's extension.
    static func from(url: URL) -> ParseFormat? {
        if url.lastPathComponent.lowercased() == "geometry.in" { return .fhi }
        // projwfc.x uses names such as `prefix.pdos_tot` and
        // `prefix.pdos_atm#1(Fe)_wfc#2(p)`, whose full suffix is not a fixed
        // extension. Route the whole standard filename family to DOSParser.
        if url.lastPathComponent.lowercased().contains(".pdos_") { return .dos }
        let ext = url.pathExtension.lowercased()
        if let f = ParseFormat(ext: ext) {
            // `.out` is ambiguous: QE PWscf, ORCA and FHI-aims all use it. When the
            // extension alone can't decide, sniff the header and let content win.
            if ext == "out", let detected = sniffOutFormat(url) { return detected }
            return f
        }
        if ext == "gz", let f = ParseFormat(ext: url.deletingPathExtension().pathExtension.lowercased()) {
            return f
        }
        // CRYSTAL band/DOS properties files historically carry no recognized
        // extension (Fortran units 9 and 8, e.g. "fort.9"/"fortran.9", and
        // "band"/"doss" stems). Route by full filename only as a fallback AFTER
        // the extension table, so a file like `band.xyz` or `doss.pdb` keeps its
        // well-known format instead of being hijacked.
        let name = url.lastPathComponent.lowercased()
        let fortranUnit = name.hasPrefix("fort") || name.contains("fort.")
                          || name.hasPrefix("fortran")
        if fortranUnit, let digits = name.split(whereSeparator: { !$0.isNumber }).last,
           digits == "9" || digits == "8" || digits == "09" || digits == "08" {
            if digits == "8" || digits == "08" { return .crystalDOS }
            return .crystalBand
        }
        if name.hasPrefix("band") || name == "band" { return .crystalBand }
        if name.hasPrefix("doss") || name == "doss" { return .crystalDOS }
        return nil
    }

    /// Peek the first lines of an `.out` file to tell QE / Orca / FHI-aims apart. CHECK
    /// QE FIRST: a QE output can mention "orca" (e.g. in a methods comparison) within its
    /// first 4 KB, so the broad substring must not pre-empt the authoritative PWSCF marker.
    ///   - QE PWscf: opens with "Program PWSCF".
    ///   - Orca: the spaced "O   R   C   A" banner (matched literally — not the bare word
    ///     "orca", which false-positives on incidental mentions in other codes' output).
    ///   - FHI-aims COORD.OUT: starts directly with three lattice-vector float-triples.
    /// Anything else falls back to QE (the most common .out producer).
    private static func sniffOutFormat(_ url: URL) -> ParseFormat? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096), let head = String(data: data, encoding: .utf8) else { return nil }
        // 1) QE first — it is the common case and can mention other code names.
        if head.contains("Program PWSCF") || head.contains("PWSCF") { return .pwo }
        // 2) Orca by its specific spaced banner only.
        if head.contains("O   R   C   A") { return .orca }
        // 3) FHI-aims: first three non-blank lines must each be exactly three floats.
        let lines = head.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.count >= 3 && lines[0...2].allSatisfy({ isNumericTriple($0) }) { return .fhi }
        return nil   // leave as the extension default (.pwo) chosen by the caller
    }

    /// True if `s` is exactly three whitespace-separated floats (a lattice-vector row).
    private static func isNumericTriple(_ s: String) -> Bool {
        let toks = s.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard toks.count == 3 else { return false }
        return toks.allSatisfy { Float($0) != nil }
    }
}
