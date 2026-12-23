import Foundation
import simd

/// The Bravais lattices of Quantum ESPRESSO, by the number `ibrav`. The vectors are the
/// ones that the documentation of pw.x (INPUT_PW, "ibrav") lists. A matrix holds them as
/// its columns, so that it turns crystal coordinates into Cartesian ones.
struct QELattice {
    static let bohr = 0.52917721067

    /// The edges in Å; 0 when not given.
    var a = 0.0, b = 0.0, c = 0.0
    /// Cosines of the angles between the axes.
    var cosBC = 0.0, cosAC = 0.0, cosAB = 0.0

    /// The primitive cell in Å. Throws a `TextProblem` without a line.
    func vectors(ibrav: Int) throws -> simd_double3x3 {
        try check(ibrav)
        let x = a / 2, y = b / 2, z = c / 2
        switch ibrav {
        case 1: return Self.cell([a, 0, 0], [0, a, 0], [0, 0, a])
        case 2: return Self.cell([-x, 0, x], [0, x, x], [-x, x, 0])
        case 3: return Self.cell([x, x, x], [-x, x, x], [-x, -x, x])
        case -3: return Self.cell([-x, x, x], [x, -x, x], [x, x, -x])
        case 4: return Self.cell([a, 0, 0], tilted(a, -0.5, towards: [0, 1, 0]), [0, 0, c])
        case 5:
            // The threefold axis is along z.
            let tx = a * ((1 - cosAB) / 2).squareRoot()
            let ty = a * ((1 - cosAB) / 6).squareRoot()
            let tz = a * ((1 + 2 * cosAB) / 3).squareRoot()
            let twoTy = 2 * ty
            return Self.cell([tx, -ty, tz], [0, twoTy, tz], [-tx, -ty, tz])
        case -5:
            // The threefold axis is along (1, 1, 1).
            let ty = ((1 - cosAB) / 6).squareRoot()
            let tz = ((1 + 2 * cosAB) / 3).squareRoot()
            let u = a * (tz - 8.0.squareRoot() * ty) / 3.0.squareRoot()
            let v = a * (tz + 2.0.squareRoot() * ty) / 3.0.squareRoot()
            return Self.cell([u, v, v], [v, u, v], [v, v, u])
        case 6: return Self.cell([a, 0, 0], [0, a, 0], [0, 0, c])
        case 7: return Self.cell([x, -x, z], [x, x, z], [-x, -x, z])
        case 8: return Self.cell([a, 0, 0], [0, b, 0], [0, 0, c])
        case 9: return Self.cell([x, y, 0], [-x, y, 0], [0, 0, c])
        case -9: return Self.cell([x, -y, 0], [x, y, 0], [0, 0, c])
        case 91: return Self.cell([a, 0, 0], [0, y, -z], [0, y, z])
        case 10: return Self.cell([x, 0, z], [x, y, 0], [0, y, z])
        case 11: return Self.cell([x, y, z], [-x, y, z], [-x, -y, z])
        case 12: return Self.cell([a, 0, 0], tilted(b, cosAB, towards: [0, 1, 0]), [0, 0, c])
        case -12: return Self.cell([a, 0, 0], [0, b, 0], tilted(c, cosAC, towards: [0, 0, 1]))
        case 13: return Self.cell([x, 0, -z], tilted(b, cosAB, towards: [0, 1, 0]), [x, 0, z])
        // Until version 6.4 the first two vectors were (a/2, -b/2, 0) and (a/2, b/2, 0).
        case -13: return Self.cell([x, y, 0], [-x, y, 0], tilted(c, cosAC, towards: [0, 0, 1]))
        default: return try triclinic()
        }
    }

    /// The axes that crystallographers use, in the frame of `vectors(ibrav:)`.
    func conventionalAxes(ibrav: Int, hexagonal: Bool) throws -> simd_double3x3 {
        switch ibrav {
        case 2, 3, -3: return try vectors(ibrav: 1)
        case 7: return try vectors(ibrav: 6)
        case 9, -9, 91, 10, 11: return try vectors(ibrav: 8)
        case 13: return try vectors(ibrav: 12)
        case -13: return try vectors(ibrav: -12)
        case 5 where hexagonal, -5 where hexagonal:
            let (a, b, c) = try vectors(ibrav: ibrav).columns
            return Self.cell(a - b, b - c, a + b + c)
        default: return try vectors(ibrav: ibrav)
        }
    }

    static func cell(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> simd_double3x3 {
        simd_double3x3(columns: (a, b, c))
    }

    /// A vector that leans from the x axis towards another axis, at an angle with this cosine.
    private func tilted(_ length: Double, _ cosine: Double, towards axis: SIMD3<Double>) -> SIMD3<Double> {
        let sine = (1 - cosine * cosine).squareRoot()
        var direction: SIMD3<Double> = sine * axis
        direction.x += cosine
        return length * direction
    }

    private func triclinic() throws -> simd_double3x3 {
        let sinAB = (1 - cosAB * cosAB).squareRoot()
        let y = (cosBC - cosAC * cosAB) / sinAB
        let square = 1 - cosAC * cosAC - y * y
        guard square > 0 else { throw TextProblem(reason: "no cell has these three angles") }
        let third = SIMD3<Double>(cosAC, y, square.squareRoot())
        return Self.cell([a, 0, 0], tilted(b, cosAB, towards: [0, 1, 0]), c * third)
    }

    // MARK: Which constants a lattice needs

    private func check(_ ibrav: Int) throws {
        var needsB = false, needsC = false
        var cosines: [Double] = []
        switch ibrav {
        case 1, 2, 3, -3: break
        case 4, 6, 7: needsC = true
        case 5, -5: cosines = [cosAB]
        case 8, 9, -9, 91, 10, 11: (needsB, needsC) = (true, true)
        case 12, 13: (needsB, needsC, cosines) = (true, true, [cosAB])
        case -12, -13: (needsB, needsC, cosines) = (true, true, [cosAC])
        case 14: (needsB, needsC, cosines) = (true, true, [cosBC, cosAC, cosAB])
        default: throw TextProblem(reason: "ibrav = \(ibrav) is no lattice of Quantum ESPRESSO")
        }
        func require(_ length: Double, _ names: String) throws {
            guard length > 0 else {
                throw TextProblem(reason: "ibrav = \(ibrav) needs a positive \(names)")
            }
        }
        try require(a, "celldm(1) or A")
        if needsB { try require(b, "celldm(2) or B") }
        if needsC { try require(c, "celldm(3) or C") }
        // The three equal angles of a rhombohedral cell add up to less than 360 degrees.
        let lowest = abs(ibrav) == 5 ? -0.5 : -1
        for cosine in cosines where !(cosine > lowest && cosine < 1) {
            throw TextProblem(reason: "ibrav = \(ibrav) needs the cosine of an angle, and \(cosine) is none")
        }
    }
}
