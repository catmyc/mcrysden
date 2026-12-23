import Foundation
import simd

// MARK: - Region shape

/// The shape of an integration region. A `box` is axis-aligned in world space; a
/// `sphere` is isotropic around `center`. A UI agent binds a shape picker to the
/// cases of this enum.
enum RegionShape: String, Codable, CaseIterable {
    case box
    case sphere

    var displayName: String {
        switch self {
        case .box: return "Box"
        case .sphere: return "Sphere"
        }
    }
}

// MARK: - Integration region

/// An axis-aligned (box) or isotropic (sphere) region in world (Cartesian, Å)
/// space. A UI agent binds sliders/pickers to `center`, `halfExtents`, and
/// `radius`; `contains`, `volume`, and `isValid` drive the integration.
struct IntegrationRegion: Codable, Equatable {
    var shape: RegionShape = .box
    var center: SIMD3<Float> = .zero
    var halfExtents: SIMD3<Float> = SIMD3<Float>(2, 2, 2)
    var radius: Float = 2

    /// True iff `p` is inside the region. Any non-finite component yields false.
    func contains(_ p: SIMD3<Float>) -> Bool {
        guard p.x.isFinite && p.y.isFinite && p.z.isFinite else { return false }
        switch shape {
        case .box:
            let d = p - center
            return abs(d.x) <= halfExtents.x
                && abs(d.y) <= halfExtents.y
                && abs(d.z) <= halfExtents.z
        case .sphere:
            let d = p - center
            return simd_dot(d, d) <= radius * radius
        }
    }

    /// World-space axis-aligned bounding box of the region.
    var boundingBox: (min: SIMD3<Float>, max: SIMD3<Float>) {
        switch shape {
        case .box:
            return (center - halfExtents, center + halfExtents)
        case .sphere:
            let r = SIMD3<Float>(repeating: radius)
            return (center - r, center + r)
        }
    }

    /// Geometric volume in Å³. Returns 0 for degenerate / non-finite geometry.
    var volume: Float {
        switch shape {
        case .box:
            let hx = halfExtents.x, hy = halfExtents.y, hz = halfExtents.z
            guard hx.isFinite && hy.isFinite && hz.isFinite,
                  hx > 0, hy > 0, hz > 0 else { return 0 }
            return 8 * abs(hx * hy * hz)
        case .sphere:
            guard radius.isFinite, radius > 0 else { return 0 }
            return (4.0 / 3.0) * .pi * radius * radius * radius
        }
    }

    /// True iff the geometry is finite and the volume is strictly positive.
    var isValid: Bool { volume > 0 }
}

// MARK: - Integration result

/// The outcome of integrating a scalar field over a region. `summary` is a
/// compact, deterministic, single-line readout for display.
struct RegionIntegrationResult: Equatable {
    let integral: Float
    let mean: Float
    let volume: Float
    let sampleCount: Int
    let minValue: Float
    let maxValue: Float

    var summary: String {
        "∫ = \(Self.formatCompact(integral)) field·Å³ · mean \(Self.formatCompact(mean)) · vol \(Self.formatCompact(volume)) Å³ · \(Self.formatCount(sampleCount)) samples"
    }

    /// Compact scientific notation with 3 fractional digits (e.g. "1.234e+00").
    private static func formatCompact(_ v: Float) -> String {
        guard v.isFinite else { return "nan" }
        return String(format: "%.3e", v)
    }

    /// Comma-grouped decimal (e.g. 12345 -> "12,345").
    private static func formatCount(_ n: Int) -> String {
        let s = String(n)
        var result = ""
        for (i, ch) in s.enumerated() {
            if i > 0 && (s.count - i) % 3 == 0 { result.append(",") }
            result.append(ch)
        }
        return result
    }
}

// MARK: - Integration engine

/// Integrates a `ScalarField` over a region or over all of it. Only the space that the field covers
/// counts: nothing is known about the values outside.
enum RegionIntegration {
    /// Upper limit for the number of points at which a region is sampled.
    static let maxSamples = 4_000_000

    /// Integrates over the part of `region` that the field covers. `volume` and `mean` refer to that
    /// part. Returns nil for a malformed field or region, when nothing is covered, and when cancelled.
    ///
    /// The region is sampled on a regular lattice, with trilinear interpolation of the grid values.
    static func integrate(field: ScalarField, region: IntegrationRegion,
                          isCancelled: () -> Bool = { false }) -> RegionIntegrationResult? {
        guard isUsable(field), region.isValid, let toFraction = inverseAxes(of: field) else { return nil }
        let covered = coveredBox(of: region, field: field)
        let size = covered.high - covered.low
        guard size.min() > 0, size.isFinite else { return nil }

        // Two samples for each grid step resolve the interpolated field, and 16 a small region.
        let counts = sampleCounts(size: size, spacing: shortestStep(of: field) / 2)
        let step = SIMD3<Double>(size.x / Double(counts.x), size.y / Double(counts.y), size.z / Double(counts.z))
        var sum = 0.0
        var inside = 0
        var outside = 0
        var low = Float.infinity
        var high = -Float.infinity
        for z in 0..<counts.z {
            if isCancelled() { return nil }
            for y in 0..<counts.y {
                for x in 0..<counts.x {
                    // The middle of each small box, so that no sample lies on the surface of the region.
                    let place = SIMD3<Double>(Double(x) + 0.5, Double(y) + 0.5, Double(z) + 0.5)
                    let point = covered.low + place * step
                    guard region.contains(point.float) else { continue }
                    guard let value = interpolate(field, at: toFraction * (point - field.origin.double)) else {
                        outside += 1
                        continue
                    }
                    sum += Double(value)
                    low = min(low, value)
                    high = max(high, value)
                    inside += 1
                }
            }
        }
        guard inside > 0 else { return nil }
        let mean = sum / Double(inside)
        // The exact volume if everything is covered, otherwise that of the samples.
        let isComplete = covered.isComplete && outside == 0
        let volume = isComplete ? Double(region.volume) : Double(inside) * step.x * step.y * step.z
        return RegionIntegrationResult(integral: Float(mean * volume), mean: Float(mean), volume: Float(volume),
                                       sampleCount: inside, minValue: low, maxValue: high)
    }

    /// Integrates over the whole field with the trapezoidal rule. Grids of crystals repeat the first
    /// plane at the end, so this counts every point of a unit cell once.
    static func integrateAll(field: ScalarField) -> RegionIntegrationResult? {
        guard isUsable(field), inverseAxes(of: field) != nil else { return nil }
        func weight(_ index: Int, _ count: Int) -> Double { index == 0 || index == count - 1 ? 0.5 : 1 }
        var sum = 0.0
        for z in 0..<field.nz {
            for y in 0..<field.ny {
                var row = 0.0
                for x in 0..<field.nx { row += weight(x, field.nx) * Double(field.value(x, y, z)) }
                sum += row * weight(y, field.ny) * weight(z, field.nz)
            }
        }
        let volume = abs(axes(of: field).determinant)
        let mean = sum / Double((field.nx - 1) * (field.ny - 1) * (field.nz - 1))
        return RegionIntegrationResult(integral: Float(mean * volume), mean: Float(mean), volume: Float(volume),
                                       sampleCount: field.values.count, minValue: field.values.min() ?? 0,
                                       maxValue: field.values.max() ?? 0)
    }

    // MARK: - Private helpers

    private static func isUsable(_ field: ScalarField) -> Bool {
        guard field.nx >= 2, field.ny >= 2, field.nz >= 2, field.vec.count >= 3, field.origin.isFinite,
              field.vec.allSatisfy({ $0.isFinite }) else { return false }
        let plane = field.nx.multipliedReportingOverflow(by: field.ny)
        let total = plane.partialValue.multipliedReportingOverflow(by: field.nz)
        return !plane.overflow && !total.overflow && total.partialValue == field.values.count
            && field.values.allSatisfy(\.isFinite)
    }

    private static func axes(of field: ScalarField) -> simd_double3x3 {
        simd_double3x3(field.vec[0].double, field.vec[1].double, field.vec[2].double)
    }

    /// Turns a position relative to the origin into fractions of the three axes.
    private static func inverseAxes(of field: ScalarField) -> simd_double3x3? {
        let axes = self.axes(of: field)
        return abs(axes.determinant) > 1e-12 ? axes.inverse : nil
    }

    private static func shortestStep(of field: ScalarField) -> Double {
        let counts = [field.nx, field.ny, field.nz]
        let steps = (0..<3).map { axis in length(field.vec[axis].double) / Double(counts[axis] - 1) }
        return steps.min() ?? 1
    }

    /// The box around the region, cut to the box around the field.
    private static func coveredBox(of region: IntegrationRegion, field: ScalarField)
        -> (low: SIMD3<Double>, high: SIMD3<Double>, isComplete: Bool) {
        let origin = field.origin.double
        var fieldLow = origin
        var fieldHigh = origin
        for axis in 0..<3 {
            let vector = field.vec[axis].double
            fieldLow += simd_min(vector, .zero)
            fieldHigh += simd_max(vector, .zero)
        }
        let box = region.boundingBox
        let low = simd_max(box.min.double, fieldLow)
        let high = simd_min(box.max.double, fieldHigh)
        return (low, high, low == box.min.double && high == box.max.double)
    }

    /// Number of samples along x, y and z, at most `maxSamples` in all.
    private static func sampleCounts(size: SIMD3<Double>, spacing: Double) -> SIMD3<Int> {
        var spacing = spacing
        let volume = size.x * size.y * size.z
        if volume.isFinite { spacing = max(spacing, cbrt(volume / Double(maxSamples / 2))) }
        var counts = SIMD3<Int>(1, 1, 1)
        for axis in 0..<3 {
            let wanted = size[axis] / spacing
            counts[axis] = wanted.isFinite ? Int(min(500, max(16, wanted.rounded(.up)))) : 16
        }
        // A flat region reaches the limit along two axes only.
        while counts.x * counts.y * counts.z > maxSamples {
            for axis in 0..<3 { counts[axis] = max(16, counts[axis] * 9 / 10) }
        }
        return counts
    }

    /// Value at a position given in fractions of the axes, or nil outside the grid.
    private static func interpolate(_ field: ScalarField, at fraction: SIMD3<Double>) -> Float? {
        let edge = 1e-6
        guard fraction.min() >= -edge, fraction.max() <= 1 + edge else { return nil }
        let steps = SIMD3<Double>(Double(field.nx - 1), Double(field.ny - 1), Double(field.nz - 1))
        let place = simd_clamp(fraction, SIMD3<Double>(repeating: 0), SIMD3<Double>(repeating: 1)) * steps
        let ix = min(field.nx - 2, Int(place.x))
        let iy = min(field.ny - 2, Int(place.y))
        let iz = min(field.nz - 2, Int(place.z))
        let tx = Float(place.x - Double(ix))
        let ty = Float(place.y - Double(iy))
        let tz = Float(place.z - Double(iz))
        func alongX(_ y: Int, _ z: Int) -> Float {
            field.value(ix, y, z) * (1 - tx) + field.value(ix + 1, y, z) * tx
        }
        let front = alongX(iy, iz) * (1 - ty) + alongX(iy + 1, iz) * ty
        let back = alongX(iy, iz + 1) * (1 - ty) + alongX(iy + 1, iz + 1) * ty
        return front * (1 - tz) + back * tz
    }
}
