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
        let shown = Set(try structureBuffers().sources)
        let steps = 8
        var dashes: [SIMD3<Float>] = []
        for pair in scene.hbondPairs {
            guard shown.contains(pair.donor), shown.contains(pair.hydrogen), shown.contains(pair.acceptor) else { continue }
            let start = scene.atoms[pair.hydrogen].coord
            // In a crystal the acceptor may be a periodic image.
            let end = pair.acceptorImage ?? scene.atoms[pair.acceptor].coord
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
        let lines = try cached(\.measurement) { try makeLines(Renderer.measurementSegments(scene)) }
        pass.encoder.setDepthStencilState(depthStates.overlay)
        drawLines(lines, color: SIMD3(0.2, 0.6, 1), pass)
        pass.encoder.setDepthStencilState(depthStates.solid)
    }

    /// A distance is drawn to the nearest periodic image, as in its readout; other
    /// measurements join the selected atoms directly.
    private static func measurementSegments(_ scene: Scene) -> [SIMD3<Float>] {
        if scene.measurementMode == .distance { return distanceSegment(scene) ?? [] }
        let points = scene.selectedAtoms.map { index in
            scene.atoms.indices.contains(index) ? scene.atoms[index].coord : SIMD3(repeating: .nan)
        }
        return zip(points, points.dropFirst()).flatMap { from, to in
            from.isFinite && to.isFinite ? [from, to] : []
        }
    }

    /// Uses only the stored result for the current selection, so the line and the
    /// readout always agree.
    private static func distanceSegment(_ scene: Scene) -> [SIMD3<Float>]? {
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
