import Foundation
import simd

import MolEnvParse

/// Copies C parser results into Swift values; no C pointer outlives the call.
extension Parser {
    static func copyOut(_ s: MolEnvScene) -> LoadedScene {
        var s = s
        var out = LoadedScene()
        out.symmetryInputCompleteness = SymmetryInputCompleteness.fromC(s.symmetry_completeness)
        out.isCrystal = s.is_crystal != 0
        out.periodicDim = Int(s.periodic_dim)
        out.title = withUnsafePointer(to: &s.title) { ptr in
            String(cString: UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self))
        }
        out.atoms = readAtoms(s)
        out.bonds = readBonds(s)
        // A DATAGRID block is either 3D (a volumetric ScalarField) or 2D (a flat
        // color-plane grid). The C parser records which in g.dim; bridge each to
        // its own field so the right renderer/overlay wins.
        if let gPtr = s.grid {
            let dim = gPtr.pointee.dim
            if dim == 2 { out.grid2D = readGrid2D(gPtr.pointee) }
            else { out.scalarField = readGrid(gPtr.pointee) }
        }
        if s.is_crystal != 0 {
            let cell = withUnsafePointer(to: &s.cell) { ptr in
                ptr.withMemoryRebound(to: Float.self, capacity: 9) {
                    Array(UnsafeBufferPointer(start: $0, count: 9))
                }
            }
            out.cell = Cell(a: SIMD3(cell[0], cell[1], cell[2]),
                           b: SIMD3(cell[3], cell[4], cell[5]),
                           c: SIMD3(cell[6], cell[7], cell[8]))
        }
        return out
    }

    static func readAtoms(_ s: MolEnvScene) -> [Atom] {
        let natoms = Int(s.natoms)
        guard natoms > 0, let atomsPtr = s.atoms else { return [] }
        // Read each MolEnvAtom BY FIELD, not by a hand-computed byte offset. The
        // Swift/C bridge imports the C layout verbatim, so every access below is
        // compiled against the real field offsets of `struct MolEnvAtom`. If that
        // struct is ever relaid out or a field renamed, this fails to compile
        // instead of silently mapping coordinates, Z and label onto the wrong
        // bytes (which was the risk of the raw-offset version above).
        let buffer = UnsafeBufferPointer(start: atomsPtr, count: natoms)
        return buffer.map { a -> Atom in
            let coord = a.coord
            let atomicNumber = Int(a.atomic_number)
            return Atom(coord: SIMD3<Float>(coord.0, coord.1, coord.2),
                        atomicNumber: atomicNumber,
                        label: labelString(a.label))
        }
    }

    /// Convert a C `char label[8]` (imported as an 8-CChar tuple) into a String,
    /// stopping at the first NUL. The C parsers always NUL-terminate via
    /// `snprintf(..., sizeof-1)`, so at least the final byte is `\0`.
    static func labelString(_ label: (CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar)) -> String {
        let all = [label.0, label.1, label.2, label.3, label.4, label.5, label.6, label.7]
        let end = all.firstIndex(of: 0) ?? all.count
        var chars = Array(all[0..<end])
        chars.append(0)
        return chars.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    static func readBonds(_ s: MolEnvScene) -> [Bond] {
        let nbonds = Int(s.nbonds)
        guard nbonds > 0, let bondsPtr = s.bonds else { return [] }
        let buf = UnsafeBufferPointer(start: bondsPtr, count: nbonds)
        return buf.map {
            Bond(i: Int($0.i), j: Int($0.j),
                 image: SIMD3<Int64>($0.image.0, $0.image.1, $0.image.2))
        }
    }

    /// Bridge a C `MolEnvGrid` (a 3D `DATAGRID_3D` block) into a Swift
    /// `ScalarField`. The grid index layout in C is x-fastest (i + nx*(j + ny*k)),
    /// matching `ScalarField.index`.
    static func readGrid(_ g: MolEnvGrid) -> ScalarField? {
        guard let valuesPtr = g.values else { return nil }
        // C fixed-size arrays surface in Swift as tuples, so fields like `g.n`
        // and `g.orig` are addressed by `.0/.1/.2` rather than subscripts.
        let nx = Int(g.n.0), ny = Int(g.n.1), nz = Int(g.n.2)
        guard nx > 0, ny > 0, nz > 0 else { return nil }
        let count = nx * ny * nz
        let values = UnsafeBufferPointer(start: valuesPtr, count: count).map { $0 }
        let orig = SIMD3<Float>(g.orig.0, g.orig.1, g.orig.2)
        let vec = [
            SIMD3<Float>(g.vec.0.0, g.vec.0.1, g.vec.0.2),
            SIMD3<Float>(g.vec.1.0, g.vec.1.1, g.vec.1.2),
            SIMD3<Float>(g.vec.2.0, g.vec.2.1, g.vec.2.2),
        ]
        return ScalarField(nx: nx, ny: ny, nz: nz, origin: orig, vec: vec,
                           values: values, minValue: g.minval, maxValue: g.maxval)
    }

    /// Bridge a C `MolEnvGrid` whose `dim == 2` (a `DATAGRID_2D` block) into a
    /// Swift `Grid2D` for the color-plane overlay. The 2D grid is stored in C as
    /// nx*ny (nz==1), x-fastest; we reshape it to row-major `values[row][col]`.
    static func readGrid2D(_ g: MolEnvGrid) -> Grid2D? {
        guard let valuesPtr = g.values else { return nil }
        let cols = Int(g.n.0), rows = Int(g.n.1)
        guard cols > 0, rows > 0 else { return nil }
        let flat = UnsafeBufferPointer(start: valuesPtr, count: cols * rows).map { $0 }
        var values: [[Float]] = []
        values.reserveCapacity(rows)
        for r in 0..<rows {
            let start = r * cols
            values.append(Array(flat[start..<start + cols]))
        }
        let orig = SIMD3<Float>(g.orig.0, g.orig.1, g.orig.2)
        let vec = [
            SIMD3<Float>(g.vec.0.0, g.vec.0.1, g.vec.0.2),
            SIMD3<Float>(g.vec.1.0, g.vec.1.1, g.vec.1.2),
        ]
        // C fixed-size char arrays surface as tuples; rebind to read a C string.
        var g = g
        let ident = withUnsafePointer(to: &g.ident) { ptr in
            String(cString: UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self))
        }
        return Grid2D(cols: cols, rows: rows, origin: orig, vec: vec,
                      values: values, minValue: g.minval, maxValue: g.maxval,
                      ident: ident)
    }
}
