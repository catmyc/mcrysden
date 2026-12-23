import Foundation
import simd

/// WIEN2k .struct loader. The layout and the cell vectors are those of XCrySDen's
/// F/str2xcr.f:
///
///     title
///     F   LATTICE,NONEQUIV. ATOMS  2         lattice in columns 1-4, number of sites from 28
///     MODE OF CALC=RELA unit=bohr
///      10.684000 10.684000 10.684000 90.000000 90.000000 90.000000
///     ATOM= -1: X= .0000000  Y= .0000000  Z= .0000000
///               MULT= 1          ISPLIT= 2   number of positions; the others follow
///     Ga         NPT=  381  R0=.000100000 RMT=2.000000000  Z:31.0
///     three lines with a rotation matrix
///     ...                                    the next site
///
/// Fields have fixed columns and may touch each other. Older files leave out all the
/// words and keep the columns.
///
/// The file gives the atoms of the primitive cell. The scene shows the conventional
/// cell, so every position of a centred lattice appears two to four times.
extension Parser {
    static func loadWIEN2kStruct(_ url: URL) throws -> LoadedScene {
        var reader = WIEN2kReader(url: url, lines: try readCappedText(url).components(separatedBy: "\n"))
        return try reader.read()
    }
}

private struct WIEN2kReader {
    let url: URL
    let lines: [String]
    /// Index of the line to read next.
    var next = 0

    private struct Site {
        var positions: [SIMD3<Double>]
        var atomicNumber: Int
        var name: String
    }

    init(url: URL, lines: [String]) {
        self.url = url
        self.lines = lines
    }

    mutating func read() throws -> LoadedScene {
        _ = try line("title")
        let header = try line("lattice type")
        guard let lattice = WIEN2kLattice(String(header.prefix(4))) else {
            throw failure("unknown lattice type '\(header.prefix(4).trimmingCharacters(in: .whitespaces))'")
        }
        let countText = String(header.dropFirst(27))
        guard let siteCount = firstInteger(countText) ?? firstInteger(header),
              (1...Scene.superCellAtomCap).contains(siteCount) else {
            throw failure("the number of atoms is missing or out of range")
        }
        let isAngstrom = try line("mode of calculation").lowercased().contains("unit=ang")
        let vectors = try cellVectors(lattice, unit: isAngstrom ? 1 : Double(Parser.b2a))

        var loaded = LoadedScene()
        loaded.title = url.lastPathComponent
        loaded.isCrystal = true
        loaded.cell = Cell(a: SIMD3<Float>(vectors.0), b: SIMD3<Float>(vectors.1), c: SIMD3<Float>(vectors.2))
        for _ in 0..<siteCount {
            let site = try readSite()
            for position in site.positions {
                for shift in lattice.centring {
                    let f = wrapped(lattice.conventional(position) + shift)
                    let point: SIMD3<Double> = f.x * vectors.0 + f.y * vectors.1 + f.z * vectors.2
                    loaded.atoms.append(Atom(coord: SIMD3<Float>(point), atomicNumber: site.atomicNumber, label: site.name))
                }
            }
            guard loaded.atoms.count <= Scene.superCellAtomCap else { throw failure("more than 500,000 atoms") }
        }
        return loaded
    }

    // MARK: Records

    private mutating func cellVectors(_ lattice: WIEN2kLattice, unit: Double) throws
        -> (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) {
        let text = try line("cell constants")
        // Six fields of width 10. Files written by hand separate them with blanks.
        let columns = (0..<6).map { field(text, (10 * $0 + 1)...(10 * $0 + 10)) }.prefix { !$0.isEmpty }
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        var constants = columns.compactMap(Double.init)
        if constants.count < 3 || constants.count < columns.count { constants = words.compactMap(Double.init) }
        guard constants.count >= 3, constants.allSatisfy(\.isFinite), constants.prefix(3).allSatisfy({ $0 > 0 }) else {
            throw failure("the cell needs three lengths")
        }
        // An angle that is 0 or missing is a right one.
        let angles = (3..<6).map { $0 < constants.count && constants[$0] != 0 ? constants[$0] : 90 }
        let lengths = SIMD3(constants[0], constants[1], constants[2]) * unit
        let vectors = lattice.vectors(lengths: lengths, angles: SIMD3(angles[0], angles[1], angles[2]))
        let volume = abs(simd_dot(vectors.0, simd_cross(vectors.1, vectors.2)))
        // NaN from impossible angles fails this comparison, too.
        guard volume > 1e-6 * lengths.x * lengths.y * lengths.z, lengths.max() < 1e6 else {
            throw failure("the constants \(text.trimmingCharacters(in: .whitespaces)) do not make a cell")
        }
        return vectors
    }

    private mutating func readSite() throws -> Site {
        var positions = [try readPosition()]
        let countLine = try line("number of positions")
        guard let count = firstInteger(countLine), count > 0 else {
            throw failure("the number of positions is missing")
        }
        while positions.count < count { positions.append(try readPosition()) }

        let text = try line("name of the atom")
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        let name = words.first ?? ""
        let charge = value(after: "Z:", in: text) ?? words.last.flatMap(Double.init) ?? 0
        let atomicNumber = (1...118).contains(charge.rounded()) ? Int(charge.rounded()) : ElementTable.atomicNumber(name)
        // The rotation matrix. Files without one go on with the next site.
        for _ in 0..<3 where next < lines.count && value(after: "X=", in: lines[next]) == nil { next += 1 }
        // Some files write a zero for the O of oxygen.
        return Site(positions: positions, atomicNumber: atomicNumber,
                    name: name.contains(where: \.isLetter) ? name : ElementTable.symbol(atomicNumber))
    }

    private mutating func readPosition() throws -> SIMD3<Double> {
        let text = try line("position of an atom")
        let marked = ["X=", "Y=", "Z="].compactMap { value(after: $0, in: text) }
        let numbers = marked.count == 3 ? marked
            : [13...22, 26...35, 39...48].compactMap { Double(field(text, $0)) }
        guard numbers.count == 3, numbers.allSatisfy(\.isFinite) else {
            throw failure("the position of an atom needs three numbers")
        }
        return SIMD3(numbers[0], numbers[1], numbers[2])
    }

    // MARK: Text

    private mutating func line(_ content: String) throws -> String {
        guard next < lines.count, next < lines.count - 1 || !lines[next].isEmpty else {
            throw failure("the file ends before the \(content)")
        }
        next += 1
        return lines[next - 1]
    }

    /// The text in some columns, which count from 1.
    private func field(_ text: String, _ columns: ClosedRange<Int>) -> String {
        text.dropFirst(columns.lowerBound - 1).prefix(columns.count).trimmingCharacters(in: .whitespaces)
    }

    private func value(after mark: String, in text: String) -> Double? {
        guard let range = text.range(of: mark) else { return nil }
        let rest = text[range.upperBound...].drop { $0 == " " }
        return Double(rest.prefix { $0.isASCII && ($0.isNumber || "+-.eE".contains($0)) })
    }

    private func firstInteger(_ text: String) -> Int? {
        text.split(whereSeparator: { !("0"..."9").contains($0) }).first.flatMap { Int($0) }
    }

    /// Brings a fractional position into 0..<1. The file has 7 or 8 decimals, so
    /// 1/3 + 2/3 may fall just short of the next cell.
    private func wrapped(_ position: SIMD3<Double>) -> SIMD3<Double> {
        var result = position - position.rounded(.down)
        for axis in 0..<3 where result[axis] > 1 - 1e-6 { result[axis] = 0 }
        return result
    }

    private func failure(_ reason: String) -> ParseError {
        .parse(path: url.path, line: next, reason: reason)
    }
}

private enum WIEN2kLattice {
    case primitive, hexagonal, rhombohedral, faceCentred, bodyCentred, cxy, cyz, cxz

    init?(_ text: String) {
        let name = text.trimmingCharacters(in: .whitespaces).uppercased()
        switch name.prefix(3) {
        case "CXY": self = .cxy
        case "CYZ": self = .cyz
        case "CXZ": self = .cxz
        default:
            switch name.first {
            case "P": self = .primitive
            case "H": self = .hexagonal
            case "R": self = .rhombohedral
            case "F": self = .faceCentred
            case "B": self = .bodyCentred
            default: return nil
            }
        }
    }

    /// Lattice points in the conventional cell.
    var centring: [SIMD3<Double>] {
        let origin = SIMD3<Double>(0, 0, 0)
        switch self {
        case .primitive, .hexagonal: return [origin]
        case .rhombohedral: return [origin, SIMD3(1.0 / 3, 2.0 / 3, 1.0 / 3), SIMD3(2.0 / 3, 1.0 / 3, 2.0 / 3)]
        case .faceCentred: return [origin, SIMD3(0, 0.5, 0.5), SIMD3(0.5, 0, 0.5), SIMD3(0.5, 0.5, 0)]
        case .bodyCentred: return [origin, SIMD3(0.5, 0.5, 0.5)]
        case .cxy: return [origin, SIMD3(0.5, 0.5, 0)]
        case .cyz: return [origin, SIMD3(0, 0.5, 0.5)]
        case .cxz: return [origin, SIMD3(0.5, 0, 0.5)]
        }
    }

    /// Fractions of the conventional cell. Those of a rhombohedral lattice refer to
    /// its primitive vectors, (1 -1 1)/3, (1 2 1)/3 and (-2 -1 1)/3 of the hexagonal cell.
    func conventional(_ p: SIMD3<Double>) -> SIMD3<Double> {
        guard self == .rhombohedral else { return p }
        return SIMD3(p.x + p.y - 2 * p.z, -p.x + 2 * p.y - p.z, p.x + p.y + p.z) / 3
    }

    /// The conventional cell. Angles are in degrees.
    func vectors(lengths: SIMD3<Double>, angles: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) {
        let (a, b, c) = (lengths.x, lengths.y, lengths.z)
        let (alpha, beta, gamma) = (angles.x * .pi / 180, angles.y * .pi / 180, angles.z * .pi / 180)
        switch self {
        case .hexagonal, .rhombohedral:
            return (SIMD3(a * 3.0.squareRoot() / 2, -a / 2, 0), SIMD3(0, a, 0), SIMD3(0, 0, c))
        case .cxz:
            return (SIMD3(a * sin(gamma), a * cos(gamma), 0), SIMD3(0, b, 0), SIMD3(0, 0, c))
        case .faceCentred, .bodyCentred, .cxy, .cyz:
            return (SIMD3(a, 0, 0), SIMD3(0, b, 0), SIMD3(0, 0, c))
        case .primitive:
            // c along z, b in the yz plane
            let cosine = (cos(gamma) - cos(alpha) * cos(beta)) / (sin(alpha) * sin(beta))
            let angle = acos(cosine)
            let first = SIMD3(a * sin(angle) * sin(beta), a * cos(angle) * sin(beta), a * cos(beta))
            return (first, SIMD3(0, b * sin(alpha), b * cos(alpha)), SIMD3(0, 0, c))
        }
    }
}
