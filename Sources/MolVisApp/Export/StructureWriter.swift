
import Foundation
import simd

/// A structure-export format. `label`/`fileExtension` feed the export UI's
/// picker and the on-disk filename; the writer matches each format to what
/// makes it usable in the target program. The app reads every one of them.
enum StructureExportFormat: String, CaseIterable, Equatable {
    case xsf, cif, poscar, xyz, qeInput
    case wienStruct
    case crystalInput
    var label: String {
        switch self {
        case .xsf: return "XSF"
        case .cif: return "CIF"
        case .poscar: return "POSCAR"
        case .xyz: return "XYZ"
        case .qeInput: return "QE PWscf input"
        case .wienStruct: return "WIEN2k struct"
        case .crystalInput: return "CRYSTAL input"
        }
    }
    var fileExtension: String {
        switch self {
        case .xsf: return "xsf"
        case .cif: return "cif"
        case .poscar: return "poscar"
        case .xyz: return "xyz"
        case .qeInput: return "in"
        case .wienStruct: return "struct"
        case .crystalInput: return "d12"
        }
    }
}

/// Errors from `StructureWriter`. `description` is user-facing (CLI/UI), so it
/// names the offending format/atom rather than exposing internals.
enum StructureWriteError: Error, Equatable, CustomStringConvertible {
    case emptyAtoms
    case requiresCrystal(String)
    case nonFiniteGeometry
    case singularCell
    var description: String {
        switch self {
        case .emptyAtoms: return "no atoms to export"
        case .requiresCrystal(let name): return "\(name) export requires a unit cell"
        case .nonFiniteGeometry: return "structure contains a non-finite value"
        case .singularCell: return "unit cell is singular"
        }
    }
}

/// Serializes a structure to text in any of the supported formats. Coordinates
/// are Å throughout; fractional formats convert via the cell's inverse.
enum StructureWriter {
    /// Serialize a scene.
    static func write(_ scene: Scene, as format: StructureExportFormat) throws -> String {
        try write(atoms: scene.atoms, cell: scene.cell, title: scene.title,
                  isCrystal: scene.isCrystal, periodicDim: scene.periodicDim, as: format)
    }

    /// Lower-level variant for callers without a Scene.
    static func write(atoms: [Atom], cell: Cell?, title: String, isCrystal: Bool,
                      periodicDim: Int, as format: StructureExportFormat) throws -> String {
        guard !atoms.isEmpty else { throw StructureWriteError.emptyAtoms }
        // Skip atoms with an invalid atomic number (Z outside 1...118 — e.g. a
        // dummy "X" atom with Z=0 or an unrecognized symbol) rather than fail the
        // whole export. Every writer below derives its species/count lines from the
        // atom list it receives, so passing the filtered list keeps all headers
        // (PRIMCOORD count, XYZ lead number, POSCAR/QE species counts) consistent.
        // Warn once per export reporting how many were dropped.
        let exportAtoms = atoms.filter { $0.atomicNumber >= 1 && $0.atomicNumber <= 118 }
        let skipped = atoms.count - exportAtoms.count
        if skipped > 0 {
            print("[mcrysden] warning: skipped \(skipped) atom(s) with invalid atomic number during export")
        }
        guard !exportAtoms.isEmpty else { throw StructureWriteError.emptyAtoms }
        for a in exportAtoms {
            guard a.coord.x.isFinite && a.coord.y.isFinite && a.coord.z.isFinite else {
                throw StructureWriteError.nonFiniteGeometry
            }
        }
        switch format {
        case .xsf:
            return writeXSF(exportAtoms, cell: cell, periodicDim: periodicDim)
        case .xyz:
            return writeXYZ(exportAtoms, title: title)
        case .cif:
            let cell = try requireCell(cell, format)
            try validateCell(cell)
            return writeCIF(exportAtoms, cell: rightHanded(cell), title: title)
        case .poscar:
            let cell = try requireCell(cell, format)
            try validateCell(cell)
            return writePOSCAR(exportAtoms, cell: rightHanded(cell), title: title)
        case .qeInput:
            let cell = try requireCell(cell, format)
            try validateCell(cell)
            return writeQE(exportAtoms, cell: cell)
        case .wienStruct:
            let cell = try requireCell(cell, format)
            try validateCell(cell)
            return writeWIEN2kStruct(exportAtoms, cell: rightHanded(cell), title: title)
        case .crystalInput:
            if isCrystal, periodicDim > 0 { try validateCell(try requireCell(cell, format)) }
            return writeCRYSTAL(exportAtoms, cell: isCrystal ? cell.map(rightHanded) : nil, title: title,
                                periodicDim: periodicDim)
        }
    }

    private static func requireCell(_ cell: Cell?, _ format: StructureExportFormat) throws -> Cell {
        guard let cell else { throw StructureWriteError.requiresCrystal(format.label) }
        return cell
    }

    /// The same lattice with right-handed axes. A file that holds only lengths, angles and fractions would
    /// turn a crystal with left-handed axes into its mirror image, and VASP refuses such axes.
    private static func rightHanded(_ cell: Cell) -> Cell {
        guard dot(cell.a, cross(cell.b, cell.c)) < 0 else { return cell }
        return Cell(a: -cell.a, b: -cell.b, c: -cell.c)
    }

    /// Reject a non-finite or zero-volume (scale-invariant) cell.
    private static func validateCell(_ cell: Cell) throws {
        let comps = [cell.a.x, cell.a.y, cell.a.z, cell.b.x, cell.b.y, cell.b.z,
                     cell.c.x, cell.c.y, cell.c.z]
        guard comps.allSatisfy({ $0.isFinite }) else { throw StructureWriteError.nonFiniteGeometry }
        let vol = abs(dot(cell.a, cross(cell.b, cell.c)))
        let scale = length(cell.a) * length(cell.b) * length(cell.c)
        guard scale > 0, vol / scale > 1e-12 else { throw StructureWriteError.singularCell }
    }

    private static func writeXSF(_ atoms: [Atom], cell: Cell?, periodicDim: Int) -> String {
        var out = ""
        if let cell {
            out += ["MOLECULE", "POLYMER", "SLAB", "CRYSTAL"][min(3, max(0, periodicDim))] + "\nPRIMVEC\n"
            out += row(cell.a) + "\n"
            out += row(cell.b) + "\n"
            out += row(cell.c) + "\n"
            out += "PRIMCOORD\n\(atoms.count) 1\n"
            for a in atoms {
                out += "\(a.atomicNumber) \(row(a.coord))\n"
            }
        } else {
            // The parser reads an ATOMS block as a stream of atom lines (no
            // count line), so emit exactly that.
            out += "ATOMS\n"
            for a in atoms {
                out += "\(a.atomicNumber) \(row(a.coord))\n"
            }
        }
        return out
    }

    private static func writeXYZ(_ atoms: [Atom], title: String) -> String {
        var out = "\(atoms.count)\n\(title)\n"
        for a in atoms {
            out += "\(ElementTable.symbol(a.atomicNumber)) \(row(a.coord))\n"
        }
        return out
    }

    private static func writeCIF(_ atoms: [Atom], cell: Cell, title: String) -> String {
        let (a, b, c) = cellLengths(cell)
        let (alpha, beta, gamma) = cellAngles(cell)
        var out = "data_\(sanitizeTitle(title))\n"
        out += "_cell_length_a    \(fmt(a))\n"
        out += "_cell_length_b    \(fmt(b))\n"
        out += "_cell_length_c    \(fmt(c))\n"
        out += "_cell_angle_alpha \(fmt(alpha))\n"
        out += "_cell_angle_beta  \(fmt(beta))\n"
        out += "_cell_angle_gamma \(fmt(gamma))\n"
        out += "_symmetry_space_group_name_H-M  'P 1'\n"
        out += "_symmetry_Int_Tables_number     1\n"
        out += "loop_\n"
        out += "_atom_site_label\n"
        out += "_atom_site_type_symbol\n"
        out += "_atom_site_fract_x\n"
        out += "_atom_site_fract_y\n"
        out += "_atom_site_fract_z\n"
        let inv = cellInverse(cell)
        for (i, atom) in atoms.enumerated() {
            let f = inv * SIMD3(Double(atom.coord.x), Double(atom.coord.y), Double(atom.coord.z))
            let sym = ElementTable.symbol(atom.atomicNumber)
            out += "\(sym)\(i + 1) \(sym) \(fmt(f.x)) \(fmt(f.y)) \(fmt(f.z))\n"
        }
        return out
    }

    private static func writePOSCAR(_ atoms: [Atom], cell: Cell, title: String) -> String {
        var out = "\(title)\n1.0\n"
        out += row(cell.a) + "\n"
        out += row(cell.b) + "\n"
        out += row(cell.c) + "\n"
        var species: [Int] = []
        var counts: [Int] = []
        for a in atoms {
            if let j = species.firstIndex(of: a.atomicNumber) {
                counts[j] += 1
            } else {
                species.append(a.atomicNumber)
                counts.append(1)
            }
        }
        out += species.map { ElementTable.symbol($0) }.joined(separator: " ") + "\n"
        out += counts.map { String($0) }.joined(separator: " ") + "\n"
        out += "Direct\n"
        let inv = cellInverse(cell)
        for s in species {
            for a in atoms where a.atomicNumber == s {
                let f = inv * SIMD3(Double(a.coord.x), Double(a.coord.y), Double(a.coord.z))
                out += "\(fmt(f.x)) \(fmt(f.y)) \(fmt(f.z))\n"
            }
        }
        return out
    }

    private static func writeQE(_ atoms: [Atom], cell: Cell) -> String {
        var species: [Int] = []
        for a in atoms where !species.contains(a.atomicNumber) { species.append(a.atomicNumber) }
        var out = "&CONTROL\n"
        out += "  calculation = 'scf'\n"
        out += "  prefix = 'mcrysden'\n"
        out += "  pseudo_dir = './'\n"
        out += "  outdir = './'\n"
        out += "/\n"
        out += "&SYSTEM\n"
        out += "  ibrav = 0\n"
        out += "  nat = \(atoms.count)\n"
        out += "  ntyp = \(species.count)\n"
        out += "  ecutwfc = 40\n"
        out += "/\n"
        out += "&ELECTRONS\n"
        out += "  conv_thr = 1.0d-8\n"
        out += "/\n"
        out += "ATOMIC_SPECIES\n"
        for z in species {
            let sym = ElementTable.symbol(z)
            out += "  \(sym) \(fmt(ElementTable.mass(z))) \(sym).UPF\n"
        }
        out += "ATOMIC_POSITIONS crystal\n"
        let inv = cellInverse(cell)
        for a in atoms {
            let f = inv * SIMD3(Double(a.coord.x), Double(a.coord.y), Double(a.coord.z))
            out += "  \(ElementTable.symbol(a.atomicNumber)) \(fmt(f.x)) \(fmt(f.y)) \(fmt(f.z))\n"
        }
        out += "CELL_PARAMETERS angstrom\n"
        out += "  \(row(cell.a))\n"
        out += "  \(row(cell.b))\n"
        out += "  \(row(cell.c))\n"
        out += "K_POINTS gamma\n"
        return out
    }

    // MARK: - WIEN2k .struct

    /// WIEN2k `.struct` file in the fixed columns that WIEN2k reads, see
    /// `loadWIEN2kStruct`. Every atom is a site of its own, without symmetry
    /// operations: WIEN2k's `sgroup` and `symmetry` find them. The muffin-tin
    /// radii are placeholders for `setrmt`.
    private static func writeWIEN2kStruct(_ atoms: [Atom], cell: Cell, title: String) -> String {
        let bohr = 0.52917721067
        let (a, b, c) = cellLengths(cell)
        let (alpha, beta, gamma) = cellAngles(cell)
        // Hexagonal cells have a letter of their own.
        let isHexagonal = abs(a - b) < 1e-4 * a && abs(alpha - 90) < 1e-3 && abs(beta - 90) < 1e-3
            && abs(gamma - 120) < 1e-3
        var out = "\(sanitizeTitle(title))\n"
        out += (isHexagonal ? "H" : "P") + "   LATTICE,NONEQUIV.ATOMS:" + column(atoms.count, 3) + "\n"
        out += "MODE OF CALC=RELA unit=bohr\n"
        out += [a / bohr, b / bohr, c / bohr, alpha, beta, gamma].map { column($0, 10, 6) }.joined() + "\n"
        let inverse = cellInverse(cell)
        for (index, atom) in atoms.enumerated() {
            let point = SIMD3(Double(atom.coord.x), Double(atom.coord.y), Double(atom.coord.z))
            let f = inverse * point
            // At least 0 and less than 1, also with the digits that the file has.
            let position = [f.x, f.y, f.z].map { value in
                let rounded = (value * 1e8).rounded() / 1e8
                return column(rounded - rounded.rounded(.down), 10, 8)
            }
            out += "ATOM" + column(-(index + 1), 4) + ": X=\(position[0]) Y=\(position[1]) Z=\(position[2])\n"
            out += "          MULT= 1          ISPLIT= 8\n"
            let name = atom.label.isEmpty ? ElementTable.symbol(atom.atomicNumber) : atom.label
            out += name.prefix(10).padding(toLength: 10, withPad: " ", startingAt: 0)
            out += " NPT=  781  R0=0.00005000 RMT=   2.00000   Z:" + column(Double(atom.atomicNumber), 10, 5) + "\n"
            out += "LOCAL ROT MATRIX:   \(column(1, 10, 7))\(column(0, 10, 7))\(column(0, 10, 7))\n"
            out += "                    \(column(0, 10, 7))\(column(1, 10, 7))\(column(0, 10, 7))\n"
            out += "                    \(column(0, 10, 7))\(column(0, 10, 7))\(column(1, 10, 7))\n"
        }
        out += "   0      NUMBER OF SYMMETRY OPERATIONS\n"
        return out
    }

    private static func column(_ value: Int, _ width: Int) -> String {
        String(format: "%*d", width, value)
    }

    private static func column(_ value: Double, _ width: Int, _ decimals: Int) -> String {
        String(format: "%*.*f", width, decimals, value)
    }

    // MARK: - CRYSTAL input

    /// The geometry block of a CRYSTAL input, which all versions of the program read, see
    /// `loadCRYSTAL`. Every atom is a site of its own in the group without symmetry. A position is a
    /// fraction along the periodic directions and in Å along the others.
    private static func writeCRYSTAL(_ atoms: [Atom], cell: Cell?, title: String, periodicDim: Int) -> String {
        let kinds = ["MOLECULE", "POLYMER", "SLAB", "CRYSTAL"]
        let dimensions = cell == nil ? 0 : min(3, max(0, periodicDim))
        var lines = [sanitizeTitle(title), kinds[dimensions]]
        if dimensions == 3 { lines.append("0 0 0") }
        lines.append("1")
        var toAxes = matrix_identity_double3x3
        if let cell, dimensions > 0 {
            let (a, b, c) = cellLengths(cell)
            let (alpha, beta, gamma) = cellAngles(cell)
            let constants = dimensions == 3 ? [a, b, c, alpha, beta, gamma] : dimensions == 2 ? [a, b, gamma] : [a]
            lines.append(constants.map(fmt).joined(separator: " "))
            toAxes = axesOfCRYSTAL(cell, dimensions: dimensions)
        }
        lines.append("\(atoms.count)")
        for atom in atoms {
            let position = toAxes * SIMD3(Double(atom.coord.x), Double(atom.coord.y), Double(atom.coord.z))
            lines.append("\(atom.atomicNumber) \(frac(position.x)) \(frac(position.y)) \(frac(position.z))")
        }
        return lines.joined(separator: "\n") + "\nEND\n"
    }

    /// Turns Cartesian positions into those of a CRYSTAL input. The directions without a period are
    /// at right angles to the others there, whatever the cell of the scene has in their place.
    private static func axesOfCRYSTAL(_ cell: Cell, dimensions: Int) -> simd_double3x3 {
        var axes = [cell.a, cell.b, cell.c].map { SIMD3(Double($0.x), Double($0.y), Double($0.z)) }
        if dimensions == 1 {
            let direction = simd_normalize(axes[0])
            let helper = abs(direction.z) < 0.9 ? SIMD3<Double>(0, 0, 1) : SIMD3<Double>(0, 1, 0)
            axes[1] = simd_normalize(simd_cross(helper, direction))
            axes[2] = simd_cross(direction, axes[1])
        } else if dimensions == 2 {
            axes[2] = simd_normalize(simd_cross(axes[0], axes[1]))
        }
        return simd_double3x3(columns: (axes[0], axes[1], axes[2])).inverse
    }

    // MARK: - Geometry helpers

    private static func cellLengths(_ cell: Cell) -> (Double, Double, Double) {
        (Double(length(cell.a)), Double(length(cell.b)), Double(length(cell.c)))
    }

    private static func cellAngles(_ cell: Cell) -> (Double, Double, Double) {
        (angle(cell.b, cell.c), angle(cell.a, cell.c), angle(cell.a, cell.b))
    }

    private static func cellInverse(_ cell: Cell) -> simd_double3x3 {
        simd_double3x3(columns: (
            SIMD3(Double(cell.a.x), Double(cell.a.y), Double(cell.a.z)),
            SIMD3(Double(cell.b.x), Double(cell.b.y), Double(cell.b.z)),
            SIMD3(Double(cell.c.x), Double(cell.c.y), Double(cell.c.z)))).inverse
    }

    /// Keep only alphanumerics + underscore for a CIF `data_` block; fall back to
    /// "exported" when nothing survives.
    private static func sanitizeTitle(_ title: String) -> String {
        let kept = title.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "_"
        }
        let out = String(String.UnicodeScalarView(kept))
        return out.isEmpty ? "exported" : out
    }
}

private func angle(_ u: SIMD3<Float>, _ v: SIMD3<Float>) -> Double {
    let cos = simd_dot(u, v) / (length(u) * length(v))
    return acos(Double(max(-1, min(1, cos)))) * 180 / .pi
}

private func row(_ v: SIMD3<Float>) -> String { "\(fmt(Double(v.x))) \(fmt(Double(v.y))) \(fmt(Double(v.z)))" }

private func fmt(_ v: Double) -> String { fixed(v, decimals: 6) }

/// 8-decimal fractional coordinate — enough precision to round-trip Å positions
/// through the cell inverse within ~1e-8.
private func frac(_ v: Double) -> String { fixed(v, decimals: 8) }

/// A number without the minus sign that a rounded zero would have.
private func fixed(_ value: Double, decimals: Int) -> String {
    let text = String(format: "%.\(decimals)f", value)
    let isZero = text.allSatisfy { "-0.".contains($0) }
    return isZero && text.hasPrefix("-") ? String(text.dropFirst()) : text
}
