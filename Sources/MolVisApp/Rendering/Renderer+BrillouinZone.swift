import Metal
import simd

/// The Brillouin zone and its special points. `zone` is nil when it could not be
/// built, which is remembered as well because the attempt is slow.
struct ZoneData {
    let zone: BrillouinZone?
    let candidates: [BZCandidate]
}

/// The zone and the k-path as lines around the structure.
struct ZoneLines {
    let edges: LineBuffer
    let landmarks: LineBuffer
    let route: LineBuffer
    let nodes: LineBuffer
    let selectedNode: LineBuffer
}

extension Renderer {
    /// Uses a zone that the controller has already built for this cell.
    func installBrillouinZoneCache(bz: BrillouinZone?, candidates: [BZCandidate]) {
        buffers.zone = ZoneData(zone: bz, candidates: candidates)
        buffers.zoneLines = nil
    }

    /// Draws the zone's edges, the points to pick while a path is edited, and the path.
    func drawBrillouinZone(_ pass: ViewPass) throws {
        guard let cell = scene.cell else { return }
        let lines = try cached(\.zoneLines) { try makeZoneLines(cell) }
        drawLines(lines.edges, color: SIMD3(0.85, 0.30, 0.95), pass)
        if showBZLandmarks {
            // They can be picked, so the structure must not hide them.
            pass.encoder.setDepthStencilState(depthStates.overlay)
            drawLines(lines.landmarks, color: SIMD3(1, 1, 1), pass)
        }
        // The path runs through landmarks and along edges at the same depth.
        pass.encoder.setDepthStencilState(depthStates.blend)
        drawLines(lines.route, color: SIMD3(1.0, 0.55, 0.1), width: 3, pass)
        drawLines(lines.nodes, color: SIMD3(0.2, 0.8, 1.0), width: 2, pass)
        drawLines(lines.selectedNode, color: SIMD3(0.2, 1.0, 0.3), width: 2, pass)
        pass.encoder.setDepthStencilState(depthStates.solid)
    }

    private func makeZoneLines(_ cell: Cell) throws -> ZoneLines {
        let data = cached(\.zone) {
            let zone = BrillouinZone.build(cell: cell, atoms: scene.baseAtoms)
            return ZoneData(zone: zone, candidates: zone?.candidates() ?? [])
        }
        let none = LineBuffer(points: nil, count: 0)
        guard let zone = data.zone else {
            return ZoneLines(edges: none, landmarks: none, route: none, nodes: none, selectedNode: none)
        }
        let placed = BZPresentation(bz: zone, scene: scene)
        guard placed.inv.isFinite, placed.inv > 0,
              placed.displayedHalfExtent.isFinite, placed.displayedHalfExtent > 1e-5 else {
            return ZoneLines(edges: none, landmarks: none, route: none, nodes: none, selectedNode: none)
        }
        let edges = zone.faces.flatMap { face -> [SIMD3<Float>] in
            let corners = face.map { placed.world(cartesian: $0) }
            return corners.indices.flatMap { [corners[$0], corners[($0 + 1) % corners.count]] }
        }
        let landmarks = data.candidates.flatMap {
            Renderer.crossLineSegments(placed.world(cartesian: $0.cartesian), half: placed.landmarkHalfExtent)
        }
        let nodes = scene.kPathPoints.prefix(1024).map { placed.world(frac: $0.frac) }
        let markers = nodeMarkers(nodes, half: max(0.10, placed.displayedHalfExtent * 0.16))
        return ZoneLines(edges: try makeLines(edges), landmarks: try makeLines(landmarks),
                         route: try makeLines(routeSegments(nodes)), nodes: try makeLines(markers.others),
                         selectedNode: try makeLines(markers.selected))
    }

    /// Joins neighboring nodes unless the path is interrupted there. An undefined
    /// node is left out and not bridged.
    private func routeSegments(_ nodes: [SIMD3<Float>]) -> [SIMD3<Float>] {
        nodes.indices.dropLast().flatMap { index -> [SIMD3<Float>] in
            let from = nodes[index], to = nodes[index + 1]
            guard from.isFinite, to.isFinite, !scene.kPathBreaks.contains(index) else { return [] }
            return [from, to]
        }
    }

    private func nodeMarkers(_ nodes: [SIMD3<Float>], half: Float) -> (others: [SIMD3<Float>], selected: [SIMD3<Float>]) {
        var others: [SIMD3<Float>] = []
        var selected: [SIMD3<Float>] = []
        for (index, node) in nodes.enumerated() {
            if index == selectedKPathNode {
                selected += Renderer.starMarkerSegments(node, half: half * 1.6)
            } else {
                others += Renderer.starMarkerSegments(node, half: half)
            }
        }
        return (others, selected)
    }
}
