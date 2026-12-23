import Foundation
import MolEnvParse
import simd

/// ORCA output: a molecule. A geometry optimization prints the coordinates of
/// every cycle, and each cycle is a frame.
enum OrcaParser {
    /// Opens the list of coordinates: a rule of dashes follows, and then one line
    /// "Symbol x y z" for each atom, up to a blank line. The other lists of
    /// coordinates in the file have another unit in their title.
    static let header = "CARTESIAN COORDINATES (ANGSTROEM)"

    static func loadFrame(_ url: URL, _ frame: MolEnvFrame) throws -> LoadedScene {
        func failure(_ reason: String) -> ParseError {
            .parse(path: url.path, line: Int(frame.lines_before) + 1, reason: reason)
        }
        let text = try readText(url, of: frame)
        var atoms: [Atom] = []
        var lineNumber = 0
        var tooMany = false, changed = text.isEmpty
        text.enumerateLines { line, stop in
            lineNumber += 1
            if lineNumber == 1 { changed = !line.contains(header); stop = changed }
            guard lineNumber > 2 else { return }   // the title and its rule
            guard let atom = parseAtom(line) else { stop = true; return }
            atoms.append(atom)
            tooMany = atoms.count > 500_000
            stop = tooMany
        }
        if changed { throw failure("the file has changed since it was opened") }
        if tooMany { throw failure("more than 500,000 atoms") }
        if atoms.isEmpty { throw failure("no atoms follow the title of the coordinates") }
        var out = LoadedScene()
        out.atoms = atoms
        out.isCrystal = false
        out.title = url.lastPathComponent
        return out
    }

    private static func parseAtom(_ line: String) -> Atom? {
        let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard fields.count >= 4, let x = Float(fields[1]), let y = Float(fields[2]), let z = Float(fields[3]),
              x.isFinite, y.isFinite, z.isFinite else { return nil }
        let name = String(fields[0])
        let number = ElementTable.atomicNumber(name)
        return Atom(coord: SIMD3<Float>(x, y, z), atomicNumber: number,
                    label: number == 0 ? name : ElementTable.symbol(number))
    }
}
