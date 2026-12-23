import Foundation
import simd
import MolEnvParse

/// Quantum ESPRESSO output loader.
extension Parser {
    /// QE PWscf `.pwo` / `.out`: atoms + cell come from the C `parse_pwo`; forces,
    /// total force, total energy and optional stress come from the Swift ForceParser
    /// reading the SAME raw text. Per-atom forces are placed on the atoms by the
    /// printed index (`atom N` -> atom N-1), so they stay aligned even if an earlier
    /// block is malformed. The whole LoadedScene (structure + forceSet) bridges to
    /// `Scene`, so a QE output can finally expose forces, energy and arrows.
    static func loadPWO(_ url: URL, frameIndex: Int, computeMeshDOS: Bool = false) throws -> LoadedScene {
        let raw = try readCappedText(url)
        var out = try readWithC(url) { parse_pwo($0, Int32(clamping: frameIndex)) }
        out.title = out.title.isEmpty ? url.lastPathComponent : out.title
        // Converged forces of the requested SCF frame (frameIndex selects it via the geometry
        // block windows; see ForceParser.parse). Requires the block to match the parsed atom
        // count so a truncated block is rejected.
        if let fs = ForceParser.parse(raw, frameIndex: frameIndex, atomCount: out.atoms.count) {
            for i in 0..<min(fs.forces.count, out.atoms.count) {
                out.atoms[i].force = fs.forces[i]
            }
            out.forceSet = fs
        }
        // QE PWscf outputs can contain a final band-energy mesh in addition to
        // structural/SCF data. The band mesh is always preserved; the total DOS
        // reconstruction is opt-in via --dos (computeMeshDOS) so opening an SCF
        // output is cheap and the DOS appears only when asked for.
        if let parsedBands = BandParser.parse(raw) {
            var bands = parsedBands
            bands.cell = out.cell ?? bands.cell
            out.bandStructure = bands
            if computeMeshDOS, bands.isMesh {
                do {
                    out.densityOfStates = try DOSCalculator.make(from: bands)
                } catch {
                    throw ParseError.parse(path: url.path, line: 0,
                                           reason: "cannot derive DOS from QE mesh: \(error)")
                }
            }
        }
        return out
    }
}

/// QE PWscf band structure (`.bands` file, or a `.out` forced with `--bands`):
/// parse the `bands (ev):` k-point blocks in Swift into a BandStructure and wrap
/// it in a LoadedScene. A uniform mesh's total DOS is reconstructed only when
/// `computeMeshDOS` is true (the --dos CLI flag).
internal func loadBands(_ url: URL, computeMeshDOS: Bool = false) throws -> LoadedScene {
    let raw = try readCappedText(url)
    guard let bands = BandParser.parse(raw) else {
        throw ParseError.parse(path: url.path, line: 0, reason: "no `bands (ev):` block found")
    }
    var out = LoadedScene()
    out.bandStructure = bands
    if computeMeshDOS, bands.isMesh {
        do {
            out.densityOfStates = try DOSCalculator.make(from: bands)
        } catch {
            throw ParseError.parse(path: url.path, line: 0,
                                   reason: "cannot derive DOS from QE mesh: \(error)")
        }
    }
    out.title = url.lastPathComponent
    return out
}
