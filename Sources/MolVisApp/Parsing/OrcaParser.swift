import Foundation
import simd

// Orca geometry-optimization(.out) log: a sequence of CARTESIAN COORDINATES
// (ANGSTROEM) blocks, one per optimization cycle => multi-frame molecule. Each
// atom line is "Symbol x y z" in Angstrom (Cartesian, no cell). Mirrors how QE
// .pwo treats ionic steps as frames: frameIndex -1 => last (final) geometry,
// 0..<count => that cycle's snapshot.
enum OrcaParser {
    private static let coordHeader = "CARTESIAN COORDINATES (ANGSTROEM)"
    private static let coordSeparator = "---"

    /// Count coordinate blocks (= optimization cycles).
    static func cycleCount(_ url: URL) -> Int {
        guard let raw = try? readCappedText(url) else { return 0 }
        return raw.components(separatedBy: "\n").filter { $0.contains(coordHeader) }.count
    }

    /// Parse one coordinate block into a molecule. frameIndex -1 => last block.
    static func load(_ url: URL, frameIndex: Int) throws -> LoadedScene {
        guard let raw = try? readCappedText(url) else {
            enum E: Error { case io }
            throw E.io
        }
        let lines = raw.components(separatedBy: "\n")
        // Collect the start line of every coordinate block.
        var blockStarts: [Int] = []
        for (i, line) in lines.enumerated() where line.contains(coordHeader) {
            // Cap the number of tracked blocks: a file with an absurd number of
            // coordinate blocks is malformed and must not allocate unboundedly.
            if blockStarts.count >= 100_000 { break }
            blockStarts.append(i)
        }
        guard !blockStarts.isEmpty else { enum E: Error { case noCoords }; throw E.noCoords }
        guard frameIndex < 0 || frameIndex < blockStarts.count else {
            enum E: Error { case noCoords }; throw E.noCoords
        }
        let target = frameIndex < 0 ? blockStarts.count - 1 : frameIndex
        let start = blockStarts[target]

        // The block begins after the "-------------------" separator following the
        // header; atom lines run until a blank line or another section header.
        var idx = start
        // advance past header + separator
        while idx < lines.count, !(lines[idx].contains(coordSeparator)) { idx += 1 }
        idx += 1   // first atom line (or beyond if file is malformed)
        enum E: Error { case noAtoms; case tooManyAtoms }
        var atoms: [Atom] = []
        while idx < lines.count {
            let line = lines[idx].trimmingCharacters(in: .whitespaces)
            if line.isEmpty { break }
            let toks = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            // Reject non-finite coordinates: Float("nan")/Float("inf") return
            // non-nil, so the plain `Float(tok) != nil` check is not enough — a
            // NaN coordinate poisons framingSphere/defaultCamera downstream.
            guard toks.count >= 4, let x = Float(toks[1]), x.isFinite,
                  let y = Float(toks[2]), y.isFinite,
                  let z = Float(toks[3]), z.isFinite else { break }   // next section reached
            // Cap total atoms: a file with an absurd number of atoms must fail
            // closed rather than allocate unboundedly (matches FHI-aims).
            if atoms.count >= 500_000 { throw E.tooManyAtoms }
            let Z = ElementTable.atomicNumber(toks[0])
            let sym = Z == 0 ? toks[0] : ElementTable.symbol(Z)
            atoms.append(Atom(coord: SIMD3<Float>(x, y, z), atomicNumber: Z, label: sym))
            idx += 1
        }
        guard !atoms.isEmpty else { throw E.noAtoms }
        var out = LoadedScene()
        out.atoms = atoms
        out.isCrystal = false
        out.title = url.lastPathComponent
        return out
    }
}

// Bridge used by Parser.load — matches the frame-aware dispatch above.
internal func loadOrca(_ url: URL, frameIndex: Int) throws -> LoadedScene {
    try OrcaParser.load(url, frameIndex: frameIndex)
}

internal func orcaCycleCount(_ url: URL) -> Int {
    OrcaParser.cycleCount(url)
}
