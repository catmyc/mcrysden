import Metal
import simd

/// Hydrogen bonds and measurement lines.
extension Renderer {
    /// Dashed lines from each hydrogen to its acceptor.
    func drawHydrogenBonds(_ pass: ViewPass) throws {
        guard scene.hbondSettings.enabled, !scene.hbondPairs.isEmpty else { return }
        let lines = try cached(\.hydrogenBonds) { try makeLines(hydrogenBondDashes()) }
        let color = ColorUtil.hexColor(scene.hbondSettings.colorHex) ?? SIMD3(0.53, 0.8, 1.0)
        drawLines(lines, color: color, pass)
    }

    private func hydrogenBondDashes() throws -> [SIMD3<Float>] {
        let structure = try structureBuffers()
        let steps = 8
        var dashes: [SIMD3<Float>] = []
        for pair in scene.hbondPairs {
            guard structure.position(of: pair.donor) != nil, structure.position(of: pair.acceptor) != nil,
                  let start = structure.position(of: pair.hydrogen) else { continue }
            // In a crystal the acceptor may be a periodic image.
            let acceptor = pair.acceptorImage ?? scene.atoms[pair.acceptor].coord
            let end = start + acceptor - scene.atoms[pair.hydrogen].coord
            guard end.isFinite else { continue }
            for step in stride(from: 0, to: steps, by: 2) {
                let from = Float(step) / Float(steps)
                let to = Float(step + 1) / Float(steps)
                dashes.append(simd_mix(start, end, SIMD3(repeating: from)))
                dashes.append(simd_mix(start, end, SIMD3(repeating: to)))
            }
        }
        return dashes
    }

    /// Lines between the atoms of the current measurement, on top of everything.
    func drawMeasurements(_ pass: ViewPass) throws {
        guard scene.measurementMode != .none else { return }
        let lines = try cached(\.measurement) { try makeLines(measurementSegments()) }
        pass.encoder.setDepthStencilState(depthStates.overlay)
        drawLines(lines, color: SIMD3(0.2, 0.6, 1), pass)
        pass.encoder.setDepthStencilState(depthStates.solid)
    }

    /// A distance is drawn to the nearest periodic image, as in its readout; other
    /// measurements join the selected atoms directly. The lines start where the first
    /// atom is shown, which in a crystal may be another place in the lattice.
    private func measurementSegments() throws -> [SIMD3<Float>] {
        guard let first = scene.selectedAtoms.first, scene.atoms.indices.contains(first) else { return [] }
        let own = scene.atoms[first].coord
        let shift = (try structureBuffers().position(of: first) ?? own) - own
        guard shift.isFinite else { return [] }
        let points = scene.selectedAtoms.map { index in
            scene.atoms.indices.contains(index) ? scene.atoms[index].coord : SIMD3(repeating: .nan)
        }
        let direct = zip(points, points.dropFirst()).flatMap { from, to in
            from.isFinite && to.isFinite ? [from, to] : []
        }
        let segments = scene.measurementMode == .distance ? distanceSegment() ?? [] : direct
        return segments.map { $0 + shift }
    }

    /// Uses only the stored result for the current selection, so the line and the
    /// readout always agree.
    private func distanceSegment() -> [SIMD3<Float>]? {
        let selected = scene.selectedAtoms
        guard selected.count == 2, selected.allSatisfy(scene.atoms.indices.contains),
              let result = scene.measurementResult, result.mode == .distance,
              result.atomIndices == selected, result.value.isFinite else { return nil }
        let start = scene.atoms[selected[0]].coord
        let end = scene.atoms[selected[1]].coord
        guard start.isFinite, end.isFinite,
              let displacement = PeriodicGeometry.minimumImageDisplacement(
                  from: start, to: end, cell: scene.cell, periodicDim: scene.periodicDim),
              displacement.isFinite else { return nil }
        return [start, start + displacement]
    }
}
