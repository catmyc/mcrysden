import AppKit
import Metal
import MetalKit
import simd

/// Brillouin zone and k-path route drawing.
extension Renderer {
    func invalidateBrillouinZoneCache() {
        cachedBZ = nil; bzBuilt = false
        cachedCandidates = nil
    }

    /// Install a BZ that was built by the controller. The renderer remains the
    /// authority for invalidating this cache when its scene's cell or base atoms
    /// change, while route and appearance-only scene changes retain it.
    internal func installBrillouinZoneCache(bz: BrillouinZone?, candidates: [BZCandidate]) {
        cachedBZ = bz
        cachedCandidates = candidates
        bzBuilt = true
    }

    /// Draw the Brillouin-zone wireframe of the crystal's reciprocal lattice.
    /// The BZ lives in reciprocal space (units of 2pi/A); we normalise it by its
    /// largest extent and overlay it centered on the structure so it sits around
    /// the atoms like a reciprocal-space cage. BZ cache is invalidated by
    /// invalidateCaches when cell or baseAtoms change; this method just checks
    /// cachedBZ == nil instead of reconstructing the cache key every frame.
    @discardableResult
    func drawBrillouinZone(_ enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        guard let cell = scene.cell else { return true }
        // negative-cache a nil BZ so a failed build() does not rebuild every frame.
        if !bzBuilt {
            cachedBZ = BrillouinZone.build(cell: cell, atoms: scene.baseAtoms)
            bzBuilt = true
            bzRebuildCount += 1
            // Compute the (static) landmark candidates once per cached BZ and reuse
            // them across frames; an empty list negative-caches a nil build.
            cachedCandidates = cachedBZ?.candidates() ?? []
            bzCandidateComputeCount += 1
        }
        guard let bz = cachedBZ else { return true }
        // cachedCandidates is guaranteed non-nil here: a nil BZ is caught above and
        // negative-caches an empty list, while a non-nil BZ caches its candidates.
        let candidates = cachedCandidates ?? []
        let pres = BZPresentation(bz: bz, scene: scene)
        // inv==0 (degenerate BZ, extent <= 1e-5) collapses every mapped point onto
        // the scene center; guard against a non-finite or zero scale so a malformed
        // BZ is skipped rather than drawing a degenerate blob at the origin.
        guard pres.inv.isFinite, pres.inv > 0 else { return true }
        // Landmark geometry is shared with controller-side picking and AX framing.
        let displayedHalfExtent = pres.displayedHalfExtent
        guard displayedHalfExtent.isFinite, displayedHalfExtent > 1e-5 else { return true }
        let bzColor = SIMD3<Float>(0.85, 0.30, 0.95)
        let landmarkHalf = pres.landmarkHalfExtent                 // white BZ landmark crosses
        let routeNodeHalf = max(0.10, displayedHalfExtent * 0.16)  // larger cyan k-path nodes

        // Face wireframe (purple) — the static BZ geometry, drawn first.
        var faceSegs: [SIMD3<Float>] = []
        for face in bz.faces {
            let mapped = face.map { pres.world(cartesian: $0) }
            for i in 0..<mapped.count {
                faceSegs.append(mapped[i])
                faceSegs.append(mapped[(i + 1) % mapped.count])
            }
        }
        let faceOK = faceSegs.isEmpty ? true : drawLineBuffer(faceSegs, color: bzColor, enc: enc, frameBuffer: frameBuffer)

        // De-duplicated landmarks (white 3-axis crosses), including Gamma. The
        // candidate list is computed once per cached BZ (see bzCandidateComputeCount);
        // each maps its BZ-space Cartesian coordinate through the shared presentation,
        // and non-finite positions are skipped by the cross helper. Hidden unless the
        // user is editing the k-path on the BZ (showBZLandmarks), so the inactive
        // overlay stays uncluttered.
        var landmarkSegs: [SIMD3<Float>] = []
        if showBZLandmarks {
            for cand in candidates {
                landmarkSegs.append(contentsOf: Renderer.crossLineSegments(pres.world(cartesian: cand.cartesian), half: landmarkHalf))
            }
        }
        // Edit landmarks are actionable picking targets, so they must not vanish
        // behind the structure. Scope the always-pass state to these crosses only;
        // the face wireframe remains normally depth-tested and route rendering
        // below restores its own less-equal/no-write semantics.
        let landmarkOK: Bool
        if landmarkSegs.isEmpty {
            landmarkOK = true
        } else {
            enc.setDepthStencilState(overlayDepthState)
            landmarkOK = drawLineBuffer(landmarkSegs, color: SIMD3(1, 1, 1), enc: enc, frameBuffer: frameBuffer)
            if let depthStencilState { enc.setDepthStencilState(depthStencilState) }
        }

        // k-path route overlay: amber segments between consecutive valid nodes, and a
        // larger cyan 3-axis cross at every valid node. Drawn on top of the landmarks
        // with a `.lessEqual`/no-write depth state so equal-depth route fragments are
        // not dropped behind the white landmarks drawn a moment earlier. The normal
        // state was restored after the landmark overlay, so route fragments still
        // respect structure/BZ depth.
        // Switch to the less-equal/no-write state for the route overlay so its
        // equal-depth fragments aren't dropped behind the landmarks drawn above,
        // then restore the authoritative state for subsequent passes.
        enc.setDepthStencilState(routeDepthState)
        let routeOK = drawKPathRoute(pres: pres, routeNodeHalf: routeNodeHalf, enc: enc, frameBuffer: frameBuffer)
        if let depthStencilState { enc.setDepthStencilState(depthStencilState) }

        return faceOK && landmarkOK && routeOK
    }

    /// Draw `scene.kPathPoints` as an amber polyline (one segment per consecutive
    /// pair of VALID nodes) plus a larger cyan 3-axis cross at each valid node.
    /// Non-finite nodes are skipped without failing the frame and never bridge a
    /// segment, and the route is capped at 1024 points. Empty routes draw nothing;
    /// a one-point route draws only its node cross.
    @discardableResult
    func drawKPathRoute(pres: BZPresentation, routeNodeHalf: Float,
                                enc: MTLRenderCommandEncoder, frameBuffer: MTLBuffer?) -> Bool {
        let pts = Array(scene.kPathPoints.prefix(1024))
        // Map each node once; track which map to a finite world position.
        let mapped = pts.map { pres.world(frac: $0.frac) }
        let valid = mapped.map { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }
        let breaks = scene.kPathBreaks

        var segVerts: [SIMD3<Float>] = []
        for i in 0..<mapped.count {
            // A segment joins i and i+1 only when BOTH map validly AND there is
            // no break between them. This prevents an invalid point from bridging
            // its valid neighbours and prevents a bridge across a disconnected
            // segment boundary.
            if i + 1 < mapped.count, valid[i], valid[i + 1], !breaks.contains(i) {
                segVerts.append(mapped[i])
                segVerts.append(mapped[i + 1])
            }
        }
        // Thicker line width for the k-path route segments so the path reads
        // clearly against the BZ faces and structure. MSAA (applied during the
        // render pass) anti-aliases the edges.
        let routeLineWidth: Float = 3.0
        let amber = SIMD3<Float>(1.0, 0.55, 0.1)
        let segOK = segVerts.isEmpty ? true : drawLineBuffer(segVerts, color: amber, enc: enc, frameBuffer: frameBuffer, lineWidth: routeLineWidth)

        // Defense in depth against a stale controller index: validate against the
        // rendered node count and treat an out-of-range value as "no selection".
        // The controller clears the index on every wholesale route replacement, load,
        // reset, and frame change, but this guard ensures a missed clear can never
        // highlight the wrong node (an out-of-range index simply draws nothing).
        let sel = selectedKPathNode.flatMap { (0..<mapped.count).contains($0) ? $0 : nil }
        var nodeVerts: [SIMD3<Float>] = []
        var highlightVerts: [SIMD3<Float>] = []
        for i in 0..<mapped.count where valid[i] {
            if let sel, i == sel {
                // Highlighted (sidebar-selected) node: larger star marker in a
                // vivid green so it reads against the cyan nodes, amber segments,
                // and purple BZ faces.
                highlightVerts.append(contentsOf: Renderer.starMarkerSegments(mapped[i], half: routeNodeHalf * 1.6))
            } else {
                // Standard node: a star marker (cross + diagonals) for a more
                // prominent, beautiful readout than a plain 3-axis cross.
                nodeVerts.append(contentsOf: Renderer.starMarkerSegments(mapped[i], half: routeNodeHalf))
            }
        }
        let cyan = SIMD3<Float>(0.2, 0.8, 1.0)
        let nodeOK = nodeVerts.isEmpty ? true : drawLineBuffer(nodeVerts, color: cyan, enc: enc, frameBuffer: frameBuffer, lineWidth: routeLineWidth)
        let highlight = SIMD3<Float>(0.2, 1.0, 0.3)
        let highlightOK = highlightVerts.isEmpty ? true : drawLineBuffer(highlightVerts, color: highlight, enc: enc, frameBuffer: frameBuffer, lineWidth: routeLineWidth)
        return segOK && nodeOK && highlightOK
    }
}
