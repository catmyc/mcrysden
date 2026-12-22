import Foundation
import simd

/// WIEN2k .struct loader.
extension Parser {
    /// WIEN2k .struct crystal structure. Layout (verified against XCrySDen's
    /// struct2xsf and the 24-fixture WIEN2k example set):
    ///   <title>
    ///   <F|P|C>   LATTICE,NONEQUIV. ATOMS  <natoms>
    ///   MODE OF CALC=RELA|NONREL|...
    ///   <a> <b> <c> <alpha> <beta> <gamma>      (a,b,c in Bohr, angles degrees)
    ///   [per atom:]
    ///   ATOM= <i>: X=<x> Y=<y> Z=<z>          (fractional)
    ///          MULT= <m>  ISPLIT= <s>
    ///   <Element>   NPT= <> R0= <> RMT= <> Z: <Z>
    ///   [optional 3x3 local-rotation matrix, 3 lines]
    ///   [ <nsym> SYMMETRY OPERATIONS: ... ]
    /// a,b,c are converted Bohr->Angstrom. Fractional atoms are cartesianized via
    /// the cell; MULT replicates a site m times to consecutive atoms (all same Z).
    static func loadWIEN2kStruct(_ url: URL) throws -> LoadedScene {
        let raw = try readCappedText(url)
        let lines = raw.components(separatedBy: "\n")
        enum E: Error { case malformed(String) }
        func tok(_ s: String) -> [String] {
            s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        }
        var idx = 0
        func nextLine() -> String? { guard idx < lines.count else { return nil }; defer { idx += 1 }; return lines[idx] }

        // title (first line, may be blank)
        _ = nextLine()

        // lattice line: "<F|P|C>   LATTICE,NONEQUIV. ATOMS  <nat>"
        guard let latLine = nextLine() else { throw E.malformed("empty") }
        let latToks = tok(latLine)
        // Cap declared atoms: the reading loop honors this count, so an
        // absurd value must be rejected before it can drive unbounded work.
        guard let natoms = latToks.last.flatMap(Int.init), natoms > 0, natoms <= 500_000 else {
            throw E.malformed("bad atom count: \(latLine)")
        }
        _ = nextLine()   // MODE OF CALC=...

        // lattice params
        guard let pLine = nextLine() else { throw E.malformed("no cell") }
        // WIEN2k's Fortran cell-param line can glue adjacent floats when a field
        // overflows (e.g. "90.000000120.000000") and may run to several lines, so
        // scan for the first 6 floats rather than whitespace-splitting.
        func scanFloats(_ s: String) -> [Float] {
            var out: [Float] = []
            let pattern = #"[+-]?\d+\.?\d*(?:[eE][+-]?\d+)?"#
            if let rx = try? NSRegularExpression(pattern: pattern) {
                let ns = s as NSString
                for m in rx.matches(in: s, range: NSRange(location:0, length:ns.length)) {
                    if let v = Float(ns.substring(with: m.range)) { out.append(v) }
                }
            }
            return out
        }
        var params = scanFloats(pLine)
        while params.count < 6, let more = nextLine() { params += scanFloats(more) }
        // Reject non-finite params before Cell.fromLattice can turn them into
        // its zero-cell sentinel (Float("nan") parses as non-nil but isNaN).
        guard params.count >= 6, params.allSatisfy(\.isFinite) else {
            throw E.malformed("bad cell params")
        }
        let (a, b, c) = (params[0], params[1], params[2])
        let (alpha, beta, gamma) = (params[3], params[4], params[5])
        let cell = Cell.fromLattice(a: a * b2a, b: b * b2a, c: c * b2a,
                                    alpha: alpha, beta: beta, gamma: gamma)

        // Read atom SITES. Each site:
        //   "ATOM= <i>: X=.. Y=.. Z=.."   (or "Atom <i>: ...")  <- 1st position
        //   MULT= <m>  ISPLIT= <s>
        //   [m-1 further "<i>: X=.. Y=.. Z=.." position lines]  <- same site
        //   <Element>  NPT=<> R0=<> RMT=<> Z: <Z>                 <- element
        //   [optional LOCAL ROT MATRIX: 3 lines of 3 numbers]
        // WIEN2k emits m distinct positions per site (the ATOM line + m-1 follow-ups);
        // we emit each once. (MULT=1 => just the ATOM line.)
        var atoms: [Atom] = []
        func parseVal(_ key: String, _ t: [String]) -> Float? {
            for (i, tok) in t.enumerated() where tok.hasPrefix(key) {
                let rest = tok.dropFirst(key.count)
                if let v = Float(rest) { return v }            // "X=0.333" (attached)
                if rest.isEmpty, i + 1 < t.count {              // "X= .333" (space after =)
                    return Float(t[i + 1])
                }
            }
            return nil
        }
        func parseInt(_ key: String, _ t: [String]) -> Int? {
            for i in 0..<t.count where t[i] == key && i+1 < t.count { return Int(t[i+1]) }
            return nil
        }
        while let line = nextLine() {
            let t = tok(line)
            // site start: "ATOM= <i>:" / "Atom <i>:" (first position line)
            let firstIsAtom = (!t.isEmpty && (t[0] == "ATOM=" || t[0] == "Atom" || t[0] == "ATOM"))
            // Reject non-finite coordinates: Float("nan")/Float("inf") parse as
            // non-nil, so isFinite is required on every component.
            guard firstIsAtom, let x = parseVal("X=", t), x.isFinite,
                  let y = parseVal("Y=", t), y.isFinite,
                  let z = parseVal("Z=", t), z.isFinite else {
                // not a site-start line (symmetry ops, stray text) -> skip
                continue
            }
            var positions = [SIMD3<Float>(x, y, z)]
            // MULT line directly follows the first position line
            let mult = parseInt("MULT=", tok(nextLine() ?? "")) ?? 1
            // read the remaining (m-1) position lines, each "<i>: X=.. Y=.. Z=.."
            while positions.count < mult, let pline = nextLine() {
                let pt = tok(pline)
                // MULT position lines must also be finite (same NaN/inf risk).
                if let px = parseVal("X=", pt), px.isFinite,
                   let py = parseVal("Y=", pt), py.isFinite,
                   let pz = parseVal("Z=", pt), pz.isFinite {
                    positions.append(SIMD3<Float>(px, py, pz))
                }
            }
            // element + Z line
            let elemLine = nextLine() ?? ""
            let eTok = tok(elemLine)
            var Z = 0
            for (i, tk) in eTok.enumerated() where tk == "Z:" && i+1 < eTok.count {
                // Bound the Float before converting: a non-finite or out-of-range Z must
                // not trap and must fall back to the symbol-based resolution below.
                if let f = Float(eTok[i+1]), f.isFinite, let exact = Int(exactly: f.rounded(.towardZero)) {
                    Z = exact
                }
            }
            let symbol = eTok.first ?? ""
            // skip optional 3x3 rotation matrix (3 lines, each 3 pure numbers)
            let saved = idx
            var steps = 0
            for _ in 0..<3 {
                guard idx < lines.count, tok(lines[idx]).count == 3,
                      tok(lines[idx]).compactMap({ Float($0) }).count == 3 else { break }
                idx += 1; steps += 1
            }
            if steps != 3 { idx = saved }

            if Z == 0 { Z = Table.z(symbol) }
            let sym = symbol.isEmpty ? Table.id(Z) : symbol
            for frac in positions {
                // Cap total atoms across all sites: an absurd MULT or a runaway
                // loop must not allocate unboundedly.
                if atoms.count >= 500_000 { throw E.malformed("too many atoms") }
                let cart = cell.cartesian(frac)
                // The Cartesian result must be finite: a non-finite fractional
                // coordinate or a degenerate cell can produce inf/NaN here.
                guard cart.x.isFinite, cart.y.isFinite, cart.z.isFinite else {
                    throw E.malformed("non-finite atom position")
                }
                atoms.append(Atom(coord: cart, atomicNumber: Z, label: sym))
            }
        }

        var out = LoadedScene()
        out.atoms = atoms
        out.cell = cell
        out.isCrystal = true
        out.title = url.lastPathComponent
        return out
    }
}
