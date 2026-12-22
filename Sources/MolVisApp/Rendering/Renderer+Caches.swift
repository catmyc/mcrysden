import AppKit
import Metal
import MetalKit
import simd

/// Scene-change detection and cache invalidation.
extension Renderer {
    /// Field geometry + content equality for the scalar field, ignoring iso level
    /// and clip. Used to detect when slice textures (which sample the raw field)
    /// actually need rebuilding.
    func scalarFieldContentUnchanged(old: Scene) -> Bool {
        let a = old.scalarField, b = scene.scalarField
        guard let a, let b else { return a == nil && b == nil }
        return a.nx == b.nx && a.ny == b.ny && a.nz == b.nz
            && a.origin == b.origin && a.vec == b.vec
            && sameValueStorage(a.values, b.values)
    }

    /// Exact content equality for two immutable [Float] value arrays, with an O(1)
    /// copy-on-write fast path — no hashing, no dimension truncation.
    ///
    /// Swift Array is CoW and `ScalarField.values` is never mutated, so two arrays
    /// whose non-empty storage shares a base address hold identical content: the
    /// `sameBase` check is both sound and O(1). Empty arrays share a nil base and
    /// are always equal (`[] == []`), so the nil-base case is exact too. When
    /// storage differs we fall back to exact `==` — but that only happens at a real
    /// content mutation, never on an appearance-only edit or per-frame.
    func sameValueStorage(_ a: [Float], _ b: [Float]) -> Bool {
        let sameBase = a.withUnsafeBufferPointer { ba in
            b.withUnsafeBufferPointer { bb in ba.baseAddress == bb.baseAddress }
        }
        return sameBase || a == b
    }

    static func distanceLineCacheKey(for scene: Scene) -> DistanceLineCacheKey? {
        let selected = scene.selectedAtoms
        guard scene.measurementMode == .distance,
              selected.count == 2,
              let result = scene.measurementResult,
              result.mode == .distance,
              result.atomIndices == selected,
              result.value.isFinite else { return nil }

        let atoms = scene.atoms
        let sourceIndex = selected[0], targetIndex = selected[1]
        guard sourceIndex >= 0, sourceIndex < atoms.count,
              targetIndex >= 0, targetIndex < atoms.count else { return nil }
        let source = atoms[sourceIndex].coord
        let target = atoms[targetIndex].coord
        let cell = scene.cell.map {
            DistanceCellCacheKey(a: floatBits($0.a), b: floatBits($0.b), c: floatBits($0.c))
        }
        return DistanceLineCacheKey(
            mode: scene.measurementMode.rawValue,
            selectedAtoms: selected,
            source: floatBits(source),
            target: floatBits(target),
            cell: cell,
            periodicDim: scene.periodicDim,
            resultMode: result.mode.rawValue,
            resultAtomIndices: result.atomIndices,
            resultValue: result.value.bitPattern,
            resultSummary: result.summary
        )
    }

    static func floatBits(_ value: SIMD3<Float>) -> SIMD3<UInt32> {
        SIMD3(value.x.bitPattern, value.y.bitPattern, value.z.bitPattern)
    }

    /// Conditional cache invalidation. The renderer's `scene` is reassigned on
    /// EVERY sidebar change (the controller writes appearance fields into its
    /// Scene, which fires its own `scene.didSet → renderer.scene = scene`). Only
    /// invalidate a cache when its inputs actually changed — otherwise an
    /// appearance-only tweak (lighting, scales, background) rebuilds the BZ /
    /// iso / fermi caches every frame.
    func invalidateCaches(old: Scene) {
        if Renderer.distanceLineCacheKey(for: old) != Renderer.distanceLineCacheKey(for: scene) {
            cachedDistanceLineKey = nil
            cachedDistanceLineVertices = nil
        }

        // AO/shadow cache: invalidate when quality levels change (coords are
        // checked inside computeAOShadowFactors via the cache key).
        if old.aoQuality != scene.aoQuality || old.shadowQuality != scene.shadowQuality {
            cachedAOShadowFactors = nil
            cachedAOShadowKey = nil
        }

        // Inputs each cache depends on; recomputed cheaply from the scene.
        let oldCell = old.cell
        let newCell = scene.cell
        let sameBase = old.baseAtoms.count == scene.baseAtoms.count
            && zip(old.baseAtoms, scene.baseAtoms).allSatisfy {
                $0.coord == $1.coord && $0.atomicNumber == $1.atomicNumber
            }
        if oldCell?.a != newCell?.a || oldCell?.b != newCell?.b
            || oldCell?.c != newCell?.c || !sameBase {
            invalidateBrillouinZoneCache()
        }
        if let oldPolyKey = cachedPolyKey, oldPolyKey.selected != scene.selectedAtoms
            || oldPolyKey.atoms.count != scene.atoms.count
            || zip(oldPolyKey.atoms, scene.atoms).contains(where: { $0.coord != $1.coord || $0.atomicNumber != $1.atomicNumber })
            || oldPolyKey.bonds != scene.bonds {
            cachedPolyBuffer = nil; cachedPolyVertexCount = 0; cachedPolyKey = nil
        }
        // Transparent polyhedral cache shares the same structural key; clear it on the
        // same atom/bond/selected changes. Guarded on the cache being populated so an
        // unrelated appearance tweak doesn't spuriously rebuild the geometry.
        if let oldTPoly = cachedTransparentPoly, oldTPoly.selected != scene.selectedAtoms
            || oldTPoly.atoms.count != scene.atoms.count
            || zip(oldTPoly.atoms, scene.atoms).contains(where: { $0.coord != $1.coord || $0.atomicNumber != $1.atomicNumber })
            || oldTPoly.bonds != scene.bonds {
            cachedTransparentPoly = nil
        }
        if !isoInputsUnchanged(old: old) || old.isoSurfaces != scene.isoSurfaces || old.clipPlane != scene.clipPlane {
            // Content, geometry, iso level, spec list, or clip plane changed: any
            // existing mesh/vertex-data is stale. Bump the renderer-owned generation
            // so the per-frame IsoCacheKey comparison below forces a rebuild, and drop
            // the cached buffers/counts. Because content change is detected exactly via
            // CoW storage identity (see sameValueStorage), no O(n) scan happens on an
            // appearance-only edit where the field array storage is unchanged. Spec-list
            // and clip changes also clear the cached signature so drawIsosurface
            // rebuilds every shell against the new inputs.
            scalarFieldGeneration += 1
            cachedIsoBuffers = []
            cachedIsoKeys = []
            cachedIsoTriangleCounts = []
            cachedIsoSpecSignature = []
            cachedIsoClip = nil
        }
        // Slice textures sample the raw field (FieldSlice.sample ignores isoLevel and
        // clip), so they only rebuild when the field's geometry or content change —
        // never on a pure iso-level or clip-plane edit. Bumping a SEPARATE token keeps
        // iso/clip edits from throwing away cached slice textures. The slice plane is
        // positioned against the unit cell, so a lattice change (leaving the field
        // untouched) also shifts the sampled world-space plane and must rebuild them.
        if !scalarFieldContentUnchanged(old: old) || old.cell != scene.cell {
            sliceFieldGeneration += 1
        }
        if !fermiInputsUnchanged(old: old) || old.clipPlane != scene.clipPlane {
            // A Fermi band's content, geometry, band count, Fermi energy, or clip
            // plane changed: drop the cached per-band buffers. The per-frame rebuild
            // guard then sees the buffer count fall below fs.bands.count (or the clip
            // signature differ) and rebuilds. Per-band content change is detected
            // exactly via CoW storage identity.
            cachedFermiBuffers = []
            cachedFermiClip = nil
        }
        // Volume slice textures: invalidate when the slice params or colormap change.
        // A change in the slice list count, params, or colormap rebuilds next frame.
        let sliceParamsChanged = old.volumeSlices != scene.volumeSlices
            || old.colorPlaneColormap != scene.colorPlaneColormap
        if sliceParamsChanged {
            cachedSliceTextures = []
            cachedSliceKeys = []
        }
        // Color-plane compositing texture: invalidate when the grid content/colormap
        // changes. A nil/absent grid, or a grid value change, rebuilds next frame.
        let colorPlaneChanged = !colorPlaneInputsUnchanged(old: old)
            || old.colorPlaneColormap != scene.colorPlaneColormap
        if colorPlaneChanged {
            cachedColorPlaneTexture = nil
            cachedColorPlaneKey = nil
            cachedColorPlaneFlat = nil
        }
        // Background image: invalidate when the path changes so the next frame
        // reloads (or clears) the texture AND the cached quad buffer.
        if old.backgroundImagePath != scene.backgroundImagePath {
            cachedBgImageTexture = nil
            cachedBgImagePath = nil
            cachedBgImageDevice = nil
            cachedBgQuadBuffer = nil
            cachedBgQuadKey = (0, 0, 0, 0)
        }
    }

    func colorPlaneInputsUnchanged(old: Scene) -> Bool {
        let a = old.grid2D, b = scene.grid2D
        guard let a, let b else { return a == nil && b == nil }
        guard a.cols == b.cols, a.rows == b.rows, a.origin == b.origin, a.vec == b.vec else {
            return false
        }
        // Exact element-wise comparison. CoW storage-identity alone is unsound here: an
        // in-place value mutation that preserves row storage would be judged unchanged.
        // exact == catches every content drift (this runs only on scene reassignment, so
        // the O(n) scan is acceptable; the per-frame cache key relies on the retained flat).
        guard a.values.count == b.values.count else { return false }
        for (ra, rb) in zip(a.values, b.values) {
            if ra != rb { return false }
        }
        return true
    }

    func isoInputsUnchanged(old: Scene) -> Bool {
        // Field geometry + content unchanged (see scalarFieldContentUnchanged) AND
        // the iso level unchanged — the iso shell is surfaced at this level, so a
        // level change rebuilds the shells but leaves slice textures cached.
        return scalarFieldContentUnchanged(old: old) && old.isoLevel == scene.isoLevel
    }

    func fermiInputsUnchanged(old: Scene) -> Bool {
        let a = old.fermiSurface, b = scene.fermiSurface
        guard let a, let b else { return a == nil && b == nil }
        guard a.bands.count == b.bands.count, a.fermiEnergy == b.fermiEnergy else { return false }
        for (x, y) in zip(a.bands, b.bands) {
            if (x.nx, x.ny, x.nz, x.origin, x.vec) != (y.nx, y.ny, y.nz, y.origin, y.vec)
                || !sameValueStorage(x.values, y.values) {
                return false
            }
        }
        return true
    }

    /// Centroid of the (super)atom set, used to center overlays.
    func sceneCentroid() -> SIMD3<Float> {
        let n = scene.atoms.count
        guard n > 0 else { return SIMD3<Float>.zero }
        var c = SIMD3<Float>.zero
        for a in scene.atoms { c += a.coord }
        return c / Float(n)
    }

    func length(_ v: SIMD3<Float>) -> Float { sqrt(dot(v, v)) }
}
