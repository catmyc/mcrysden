import Foundation
import simd

extension BandStructure {
    /// The energy that separates occupied from empty states: the Fermi energy, or the middle of the
    /// gap of an insulator. It is not a result of the calculation, so no plot shows it.
    var occupationLimit: Float? {
        if let fermiEnergy { return fermiEnergy }
        guard let highestOccupied, let lowestUnoccupied else { return nil }
        return (highestOccupied + lowestUnoccupied) / 2
    }

    /// The k-points in Å⁻¹, with the factor 2π. Nil when the lattice is unknown, because the unit of
    /// the file (2π/a, or the reciprocal vectors) then has no length.
    var kPointsInInverseAngstrom: [SIMD3<Float>]? {
        guard let vectors = cell?.reciprocalVectors else { return nil }
        let basis = simd_float3x3(vectors.a, vectors.b, vectors.c)
        let volume = abs(basis.determinant)
        guard volume.isFinite, volume > 0 else { return nil }
        if kPointsAreCrystal { return kPoints.map { basis * $0.k } }
        // Both sets of vectors span the same cell, one of them in units of 2π/a.
        guard let reciprocal, reciprocal.count == 3 else { return nil }
        let unit = cbrt(volume / abs(simd_float3x3(reciprocal[0], reciprocal[1], reciprocal[2]).determinant))
        guard unit.isFinite, unit > 0 else { return nil }
        return kPoints.map { $0.k * unit }
    }
}

/// The gap between the occupied and the empty states.
struct BandGapResult {
    /// Highest occupied and lowest empty energy in eV, over all spin channels. Both are the Fermi
    /// energy in a metal.
    let vbm: Float
    let cbm: Float
    /// Both edges lie at the same k-point.
    let isDirect: Bool
    /// A band is partly filled, or the filled and the empty bands touch.
    let isMetallic: Bool
    /// Indices into `kPoints`, which lists one spin channel after the other. Zero in a metal.
    let vbmKPointIndex: Int
    let cbmKPointIndex: Int

    var gap: Float { cbm - vbm }
}

/// What the bands say about a material. Everything returns nil when the data does not determine the
/// answer.
enum BandAnalysis {
    /// ħ²/m₀ in eV·Å².
    static let hbarSquaredOverM0: Float = 7.61996

    /// Energies are printed with four decimals, and programs like to put the Fermi level right on top
    /// of the valence band. Closer energies than this count as equal.
    private static let tolerance: Float = 1e-3

    // MARK: - Gap

    /// The gap of the whole material. One spin channel with a gap does not make a half-metal an
    /// insulator. Nil without a known occupation, and when all bands are full or all are empty.
    static func bandGap(_ bands: BandStructure) -> BandGapResult? {
        guard let limit = bands.occupationLimit, limit.isFinite, bands.hasValidChannelLayout else { return nil }
        var top: Extremum?
        var bottom: Extremum?
        var isMetallic = false
        let bandCount = bands.nBands
        for channel in 0..<bands.nSpin {
            let first = channel * bands.kPointsPerSpin
            for band in 0..<bandCount {
                let points = first..<(first + bands.kPointsPerSpin)
                guard let extent = Self.extent(of: band, in: bands, at: points) else { continue }
                if extent.highest.energy <= limit + tolerance {
                    if extent.highest.energy > top?.energy ?? -.infinity { top = extent.highest }
                } else if extent.lowest.energy >= limit - tolerance {
                    if extent.lowest.energy < bottom?.energy ?? .infinity { bottom = extent.lowest }
                } else {
                    isMetallic = true
                }
            }
        }
        if let top, let bottom, bottom.energy - top.energy <= tolerance { isMetallic = true }
        if isMetallic {
            return BandGapResult(vbm: limit, cbm: limit, isDirect: false, isMetallic: true,
                                 vbmKPointIndex: 0, cbmKPointIndex: 0)
        }
        guard let top, let bottom else { return nil }
        // Several k-points can share an edge, because the path visits one twice or because they are
        // equivalent. The gap is direct if one of them has both edges.
        let count = bands.kPointsPerSpin
        let shared = (0..<count).first { place in
            let energies = (0..<bands.nSpin).flatMap { bands.kPoints[$0 * count + place].energies.prefix(bandCount) }
            return energies.contains { abs($0 - top.energy) <= tolerance }
                && energies.contains { abs($0 - bottom.energy) <= tolerance }
        }
        let indices = [top.index, bottom.index].map { index in shared.map { index / count * count + $0 } ?? index }
        return BandGapResult(vbm: top.energy, cbm: bottom.energy, isDirect: shared != nil, isMetallic: false,
                             vbmKPointIndex: indices[0], cbmKPointIndex: indices[1])
    }

    private struct Extremum {
        var energy: Float
        var index: Int
    }

    private static func extent(of band: Int, in bands: BandStructure,
                               at points: Range<Int>) -> (lowest: Extremum, highest: Extremum)? {
        var lowest = Extremum(energy: .infinity, index: 0)
        var highest = Extremum(energy: -.infinity, index: 0)
        for index in points {
            let energy = bands.kPoints[index].energies[band]
            guard energy.isFinite else { continue }
            if energy < lowest.energy { lowest = Extremum(energy: energy, index: index) }
            if energy > highest.energy { highest = Extremum(energy: energy, index: index) }
        }
        return lowest.energy.isFinite ? (lowest, highest) : nil
    }

    // MARK: - Effective mass

    /// The mass of an electron at the bottom of the conduction band, in units of the electron mass.
    static func electronMass(_ bands: BandStructure, at gap: BandGapResult) -> Float? {
        lightestMass(bands, energy: gap.cbm, index: gap.cbmKPointIndex, sign: 1)
    }

    /// The mass of a hole at the top of the valence band, in units of the electron mass.
    static func holeMass(_ bands: BandStructure, at gap: BandGapResult) -> Float? {
        lightestMass(bands, energy: gap.vbm, index: gap.vbmKPointIndex, sign: -1)
    }

    /// Several bands can share an edge. The lightest carriers dominate the transport.
    private static func lightestMass(_ bands: BandStructure, energy: Float, index: Int, sign: Float) -> Float? {
        let energies = bands.kPoints[index].energies.prefix(bands.nBands)
        let edges = energies.indices.filter { abs(energies[$0] - energy) <= tolerance }
        let masses = edges.compactMap { effectiveMass(bands, band: $0, at: index) }
        return masses.map { $0 * sign }.filter { $0 > 0 }.min()
    }

    /// m* = ħ² / (d²E/dk²) along the path at a k-point, in units of the electron mass. It is positive
    /// at the bottom of a band and negative at the top.
    ///
    /// The path can end or turn at a k-point. Then each side gives a curvature of its own, with the
    /// slope of zero that a band has at its edge, and the larger one counts.
    static func effectiveMass(_ bands: BandStructure, band: Int, at index: Int) -> Float? {
        // Between the points of a mesh the energies are interpolated along straight lines.
        guard !bands.isMesh, !bands.isInterpolated, bands.hasValidChannelLayout,
              (0..<bands.nBands).contains(band), bands.kPoints.indices.contains(index),
              let places = bands.kPointsInInverseAngstrom else { return nil }
        let first = index / bands.kPointsPerSpin * bands.kPointsPerSpin
        let channel = first..<(first + bands.kPointsPerSpin)
        let energy = bands.kPoints[index].energies[band]

        /// The way to the next k-point in another place, and the change of the energy.
        func step(_ direction: Int) -> (offset: SIMD3<Float>, length: Float, rise: Float)? {
            var other = index + direction
            while channel.contains(other) {
                let offset = places[other] - places[index]
                let length = simd_length(offset)
                if length > 1e-5 { return (offset, length, bands.kPoints[other].energies[band] - energy) }
                other += direction
            }
            return nil
        }

        var sides = [step(-1), step(1)].compactMap { $0 }
        // Much further away than the other neighbour is the start of the next part of the path.
        if let shortest = sides.map(\.length).min() { sides.removeAll { $0.length > 5 * shortest } }
        if sides.count == 2 {
            let (before, after) = (sides[0], sides[1])
            let isStraight = simd_dot(before.offset, after.offset) < -0.9995 * before.length * after.length
            if isStraight {
                let slopes = before.rise / before.length + after.rise / after.length
                return mass(curvature: 2 * slopes / (before.length + after.length))
            }
        }
        let curvatures = sides.map { 2 * $0.rise / ($0.length * $0.length) }
        return curvatures.max { abs($0) < abs($1) }.flatMap(mass(curvature:))
    }

    private static func mass(curvature: Float) -> Float? {
        guard curvature.isFinite, curvature != 0 else { return nil }
        return hbarSquaredOverM0 / curvature
    }
}
