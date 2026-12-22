import Foundation
import simd

// Bohr -> Angstrom conversion shared by the file-level structure parsers
// (FHI-aims, Gaussian .cube) that live outside the Parser enum.
fileprivate let bohr2ang: Float = 0.52917721067

// FHI-aims structure parser. Detects one of two formats from the first
// non-blank line and dispatches accordingly:
//   (a) XCrySDen-style coord.out (ported from F/fhi_coord2xcr.f):
//       <a1> <a2> <a3>        (lattice vectors as 3 columns, Bohr -> Angstrom)
//       <n_all_species>
//       [per species:]
//       <n_i_species>
//       <name>                 (element name, e.g. "Gallium", "hy_1.25")
//       (<x> <y> <z> <T/F>)*n  (Cartesian coords, Bohr -> Angstrom; flag ignored)
//   (b) Standard FHI-aims geometry.in / FHI98MD:
//       lattice_vector  x y z   (×3, Angstrom)
//       atom_frac       x y z Element   (fractional)
//       atom            x y z Element   (Cartesian, Angstrom)
internal func loadFHIaims(_ url: URL) throws -> LoadedScene {
    let raw = try readCappedText(url)
    let lines = raw.components(separatedBy: "\n")
    enum E: Error { case malformed(String) }
    func tok(_ s: String) -> [String] { s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init) }

    // Find first non-blank line to decide format.
    let firstNonBlank = lines.first {
        let line = $0.trimmingCharacters(in: .whitespaces)
        return !line.isEmpty && !line.hasPrefix("#")
    }
    let isStandard = firstNonBlank?.lowercased().hasPrefix("lattice_vector") == true ||
                     firstNonBlank?.lowercased().hasPrefix("atom_frac") == true ||
                     firstNonBlank?.lowercased().hasPrefix("atom") == true

    if isStandard {
        return try loadFHIaimsGeometryIn(lines: lines, url: url)
    }
    return try loadFHIaimsCoordOut(lines: lines)
}

/// Parse a standard FHI-aims `geometry.in` / `FHI98MD` file. Keywords:
///   `lattice_vector x y z`  — 3×, Angstrom
///   `atom_frac x y z Elem`  — fractional coordinate
///   `atom x y z Elem`       — Cartesian coordinate (Angstrom)
///   `constrain_relaxation .true.` / `.false.` — ignored
internal func loadFHIaimsGeometryIn(lines: [String], url: URL) throws -> LoadedScene {
    enum E: Error { case malformed(String) }
    func tok(_ s: String) -> [String] { s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init) }

    // Orbit关键词不敏感的匹配。
    var latticeVecs: [SIMD3<Float>] = []
    var fracAtoms: [(SIMD3<Float>, String)] = []
    var cartAtoms: [(SIMD3<Float>, String)] = []

    for raw in lines {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { continue }
        let t = tok(line)
        guard let kw = t.first?.lowercased() else { continue }
        switch kw {
        case "lattice_vector":
            // Reject non-finite components: Float("nan")/Float("inf") parse as
            // non-nil, so isFinite is required on every component.
            guard t.count >= 4, let x = Float(t[1]), x.isFinite,
                  let y = Float(t[2]), y.isFinite,
                  let z = Float(t[3]), z.isFinite else {
                throw E.malformed("bad lattice_vector: \(line)")
            }
            latticeVecs.append(SIMD3<Float>(x, y, z))
        case "atom_frac":
            guard t.count >= 5, let x = Float(t[1]), x.isFinite,
                  let y = Float(t[2]), y.isFinite,
                  let z = Float(t[3]), z.isFinite else {
                throw E.malformed("bad atom_frac: \(line)")
            }
            fracAtoms.append((SIMD3<Float>(x, y, z), t[4]))
        case "atom":
            guard t.count >= 5, let x = Float(t[1]), x.isFinite,
                  let y = Float(t[2]), y.isFinite,
                  let z = Float(t[3]), z.isFinite else {
                throw E.malformed("bad atom: \(line)")
            }
            cartAtoms.append((SIMD3<Float>(x, y, z), t[4]))
        default:
            break   // ignore `constrain_relaxation`, `empty`, etc.
        }
    }

    let hasCell = latticeVecs.count == 3
    if latticeVecs.count > 0 && !hasCell {
        throw E.malformed("geometry.in needs exactly 3 lattice_vector lines (found \(latticeVecs.count))")
    }
    if !fracAtoms.isEmpty && !hasCell {
        throw ParseError.parse(path: url.path, line: 0, reason: "atom_frac coordinates require a lattice (3 lattice_vector lines)")
    }
    let cell = hasCell ? Cell(a: latticeVecs[0], b: latticeVecs[1], c: latticeVecs[2]) : nil

    func fracToCart(_ f: SIMD3<Float>) -> SIMD3<Float> {
        f.x * latticeVecs[0] + f.y * latticeVecs[1] + f.z * latticeVecs[2]
    }

    var atoms: [Atom] = []
    for (coord, sym) in fracAtoms {
        let Z = ElementTable.atomicNumber(sym)
        if hasCell {
            let cart = fracToCart(coord)
            // fracToCart can overflow to inf with extreme fractional coords or
            // a degenerate cell; reject non-finite results.
            guard cart.x.isFinite, cart.y.isFinite, cart.z.isFinite else {
                throw E.malformed("non-finite fractional-to-Cartesian coordinate")
            }
            atoms.append(Atom(coord: cart, atomicNumber: Z, label: Z == 0 ? sym : ElementTable.symbol(Z)))
            // Incremental cap: fail before unbounded growth (matches coord.out).
            if atoms.count > 500_000 {
                throw E.malformed("too many atoms")
            }
        }
    }
    for (coord, sym) in cartAtoms {
        let Z = ElementTable.atomicNumber(sym)
        atoms.append(Atom(coord: coord, atomicNumber: Z, label: Z == 0 ? sym : ElementTable.symbol(Z)))
        // Incremental cap: fail before unbounded growth (matches coord.out).
        if atoms.count > 500_000 {
            throw E.malformed("too many atoms")
        }
    }
    // Cap total atoms: an absurd number of atom_frac/atom lines must not
    // allocate unboundedly. Belt-and-suspenders alongside the incremental
    // checks above.
    if atoms.count > 500_000 {
        throw E.malformed("too many atoms")
    }

    var out = LoadedScene()
    out.atoms = atoms
    if hasCell {
        out.cell = cell
        out.isCrystal = true
        out.periodicDim = 3
    } else {
        out.cell = nil
        out.isCrystal = false
        out.periodicDim = 0
    }
    out.title = "geometry.in"
    return out
}

/// Parse an XCrySDen-style FHI-aims `coord.out`.
internal func loadFHIaimsCoordOut(lines: [String]) throws -> LoadedScene {
    enum E: Error { case malformed(String) }
    func tok(_ s: String) -> [String] { s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init) }
    var idx = 0
    func next() -> String? { guard idx < lines.count else { return nil }; defer { idx += 1 }; return lines[idx] }

    // 3 lattice columns (read row-major but they are columns: a(j,i)).
    var cols = [SIMD3<Float>]()
    for _ in 0..<3 {
        guard let line = next() else { throw E.malformed("short lattice") }
        let t = tok(line)
        // Reject non-finite components: Float("nan")/Float("inf") parse as
        // non-nil, so isFinite is required on every component.
        guard t.count >= 3, let x = Float(t[0]), x.isFinite,
              let y = Float(t[1]), y.isFinite,
              let z = Float(t[2]), z.isFinite else {
            throw E.malformed("bad lattice vector")
        }
        let col = SIMD3<Float>(x, y, z) * bohr2ang
        // The Bohr->Angstrom scaled column must also be finite.
        guard col.x.isFinite, col.y.isFinite, col.z.isFinite else {
            throw E.malformed("non-finite lattice vector")
        }
        cols.append(col)
    }
    let cell = Cell(a: cols[0], b: cols[1], c: cols[2])
    // The derived cell vectors must all be finite: a degenerate or
    // extreme lattice can produce inf/NaN cell edges.
    let cellVals = [cell.a.x, cell.a.y, cell.a.z, cell.b.x, cell.b.y, cell.b.z,
                    cell.c.x, cell.c.y, cell.c.z]
    guard cellVals.allSatisfy(\.isFinite) else {
        throw E.malformed("non-finite cell")
    }

    // number of species
    // Cap nSpecies: an absurd species count must not drive unbounded work.
    guard let nsLine = next(), let nSpecies = Int(tok(nsLine).first ?? ""), nSpecies > 0, nSpecies <= 500_000 else {
        throw E.malformed("bad n_all_species")
    }
    var atoms: [Atom] = []
    for _ in 0..<nSpecies {
        guard let cLine = next(), let count = Int(tok(cLine).first ?? ""), count > 0, count <= 500_000 else {
            throw E.malformed("bad species count")
        }
        // Running total cap: the per-species count feeds the atom loop below,
        // so the cumulative total must stay bounded.
        if atoms.count + count > 500_000 {
            throw E.malformed("too many atoms")
        }
        guard let nameLine = next() else { throw E.malformed("bad species name") }
        let speciesName = nameLine.trimmingCharacters(in: .whitespaces)
        let Z = fhiSpeciesZ(speciesName)
        let sym = Z == 0 ? speciesName : ElementTable.symbol(Z)
        for _ in 0..<count {
            guard let line = next() else { throw E.malformed("short atom") }
            let t = tok(line)
            // Reject non-finite coordinates: Float("nan")/Float("inf") parse as
            // non-nil, so isFinite is required on every component.
            guard t.count >= 4, let x = Float(t[0]), x.isFinite,
                  let y = Float(t[1]), y.isFinite,
                  let z = Float(t[2]), z.isFinite else {
                throw E.malformed("bad atom coord")
            }
            let coord = SIMD3<Float>(x, y, z) * bohr2ang
            // The Bohr->Angstrom scaled coordinate must also be finite.
            guard coord.x.isFinite, coord.y.isFinite, coord.z.isFinite else {
                throw E.malformed("non-finite atom coord")
            }
            atoms.append(Atom(coord: coord, atomicNumber: Z, label: sym))
        }
    }

    var out = LoadedScene()
    out.atoms = atoms
    out.cell = cell
    out.isCrystal = true
    out.title = "coord.out"
    return out
}

/// Map an FHI-aims species label to an atomic number. FHI-aims writes element
/// names ("Gallium","Arsenic"); hydrogen sites are labelled "hy_<n>". XCrySDen's
/// external converter disambiguates via a separate species-list file; here we
/// resolve in-process: "hy_*" -> H, otherwise match the leading alphabetic run
/// against the element table by full name OR by symbol prefix.
private func fhiSpeciesZ(_ name: String) -> Int {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    if trimmed.lowercased().hasPrefix("hy") { return 1 }
    // FHI-aims labels species by element NAME ("Gallium","Arsenic"). Resolve it
    // by matching the leading alphabetic run against the element symbols: prefer
    // a 2-letter match ("As" for Arsenic) over a 1-letter one ("A"... doesn't
    // exist, but "Ar" would wrongly match Argon), so try symbol lengths 2 then 1.
    // Because a name like "Arsenic" starts with "Ar" (Argon) yet its true symbol
    // is "As", we align the symbol against the NAME: the symbol's letters must
    // appear at the start of the name in order. "As" matches "Arsenic" (A...s),
    // "Ar" matches "Argonic" — we pick the symbol whose name-equality holds.
    let letters = String(trimmed.prefix(while: { $0.isLetter }))
    let upper = letters.uppercased()
    // Exact full-name -> symbol is unambiguous.
    if let z = fhiNameTable[upper] { return z }
    // Otherwise fall back to 2- then 1-letter symbol prefix against the full
    // 118-element table so heavy elements resolve instead of returning 0.
    if upper.count >= 2 {
        let z = ElementTable.atomicNumber(String(upper.prefix(2)))
        if z != 0 { return z }
    }
    return ElementTable.atomicNumber(String(upper.prefix(1)))
}

/// FHI-aims element names (uppercased) -> atomic number. Covers all 118
/// elements plus common alternative spellings; built once.
private let fhiNameTable: [String: Int] = {
    var t: [String: Int] = [:]
    let pairs: [(String,Int)] = [
        ("HYDROGEN",1),("HELIUM",2),("LITHIUM",3),("BERYLLIUM",4),("BORON",5),
        ("CARBON",6),("NITROGEN",7),("OXYGEN",8),("FLUORINE",9),("NEON",10),
        ("SODIUM",11),("MAGNESIUM",12),("ALUMINIUM",13),("ALUMINUM",13),("SILICON",14),
        ("PHOSPHORUS",15),("SULFUR",16),("SULPHUR",16),("CHLORINE",17),("ARGON",18),
        ("POTASSIUM",19),("CALCIUM",20),("SCANDIUM",21),("TITANIUM",22),("VANADIUM",23),
        ("CHROMIUM",24),("MANGANESE",25),("IRON",26),("COBALT",27),("NICKEL",28),
        ("COPPER",29),("ZINC",30),("GALLIUM",31),("GERMANIUM",32),("ARSENIC",33),
        ("SELENIUM",34),("BROMINE",35),("KRYPTON",36),("RUBIDIUM",37),("STRONTIUM",38),
        ("YTTRIUM",39),("ZIRCONIUM",40),("NIOBIUM",41),("MOLYBDENUM",42),("TECHNETIUM",43),
        ("RUTHENIUM",44),("RHODIUM",45),("PALLADIUM",46),("SILVER",47),("CADMIUM",48),
        ("INDIUM",49),("TIN",50),("ANTIMONY",51),("TELLURIUM",52),("IODINE",53),
        ("XENON",54),("CESIUM",55),("BARIUM",56),("LANTHANUM",57),("CERIUM",58),
        ("PRASEODYMIUM",59),("NEODYMIUM",60),("PROMETHIUM",61),("SAMARIUM",62),
        ("EUROPIUM",63),("GADOLINIUM",64),("TERBIUM",65),("DYSPROSIUM",66),("HOLMIUM",67),
        ("ERBIUM",68),("THULIUM",69),("YTTERBIUM",70),("LUTETIUM",71),("HAFNIUM",72),
        ("TANTALUM",73),("TUNGSTEN",74),("RHENIUM",75),("OSMIUM",76),("IRIDIUM",77),
        ("PLATINUM",78),("GOLD",79),("MERCURY",80),("THALLIUM",81),("LEAD",82),
        ("BISMUTH",83),("POLONIUM",84),("ASTATINE",85),("RADON",86),("FRANCIUM",87),
        ("RADIUM",88),("ACTINIUM",89),("THORIUM",90),("PROTACTINIUM",91),("URANIUM",92),
        ("NEPTUNIUM",93),("PLUTONIUM",94),("AMERICIUM",95),("CURIUM",96),("BERKELIUM",97),
        ("CALIFORNIUM",98),("EINSTEINIUM",99),("FERMIUM",100),("MENDELEVIUM",101),
        ("NOBELIUM",102),("LAWRENCIUM",103),("RUTHERFORDIUM",104),("DUBNIUM",105),
        ("SEABORGIUM",106),("BOHRIUM",107),("HASSIUM",108),("MEITNERIUM",109),
        ("DARMSTADTIUM",110),("ROENTGENIUM",111),("COPERNICIUM",112),("NIHONIUM",113),
        ("FLEROVIUM",114),("MOSCOVIUM",115),("LIVERMORIUM",116),("TENNESSINE",117),
        ("OGANESSON",118)
    ]
    for (n, z) in pairs { t[n] = z }
    return t
}()
