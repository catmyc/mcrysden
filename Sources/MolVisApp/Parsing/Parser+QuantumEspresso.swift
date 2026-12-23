import Foundation
import simd
import MolEnvParse

/// Quantum ESPRESSO output loader.
extension Parser {
    /// One ionic step of a PWscf output. The C parser reads atoms and cell; forces,
    /// energy and stress come from `ForceParser`, which gets the same part of the
    /// file. A force belongs to the atom with its printed number.
    static func loadPWOFrame(_ url: URL, _ frame: MolEnvFrame, forceBlocks: Int,
                             bands: BandStructure?) throws -> LoadedScene {
        var frame = frame
        var out = try readWithC(url) { molenv_read_pwo_frame($0, &frame) }
        let output = try readText(url, of: frame)
        if let forces = ForceParser.parse(output, atomCount: out.atoms.count, blocksInFile: forceBlocks) {
            for index in out.atoms.indices { out.atoms[index].force = forces.forces[index] }
            out.forceSet = forces
        }
        if var bands {
            bands.cell = out.cell ?? bands.cell
            out.bandStructure = bands
        }
        return out
    }

    /// Total density of states of a uniform k-point mesh. Only made on request
    /// (`--dos`), so that opening an output stays quick.
    static func addMeshDOS(to loaded: inout LoadedScene, url: URL) throws {
        guard let bands = loaded.bandStructure, bands.isMesh else { return }
        do {
            loaded.densityOfStates = try DOSCalculator.make(from: bands)
        } catch {
            throw ParseError.parse(path: url.path, line: 0,
                                   reason: "cannot derive DOS from QE mesh: \(error)")
        }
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
    if computeMeshDOS { try Parser.addMeshDOS(to: &out, url: url) }
    out.title = url.lastPathComponent
    return out
}
