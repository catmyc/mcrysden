import Foundation
import simd

/// A band surface prepared for drawing: its box and its coloured points in model space, where the
/// energy points up. Nothing here depends on the view, so turning the plot only projects points.
struct BandSurfaceModel {
    struct Problem: Error {
        let message: String
    }

    struct Sheet {
        let name: String
        /// Row after row, `pointsPerSide` in each.
        let points: [SIMD3<Float>]
        let colors: [UInt8]
    }

    /// The energies from the floor to the top of the box.
    let energies: ClosedRange<Double>
    /// The energies of the bands, which are also the ends of the colour map. Nil without bands.
    let bandEnergies: ClosedRange<Double>?
    /// The Fermi energy, if it lies between the shown bands.
    let fermiEnergy: Double?
    /// The corners of the floor around its centre: start, end of k₁, opposite corner, end of k₂.
    let corners: [SIMD2<Float>]
    let cornerNames: [String]
    /// From the centre of the box to its top.
    let halfHeight: Float
    /// Lengths of the k₁ and k₂ edges in `unit`.
    let edgeLengths: [Double]
    let unit: String
    let pointsPerSide: Int
    let sheets: [Sheet]

    init(_ surface: BandSurface) throws {
        try Self.check(surface)
        let shown = Double(surface.energyMin)...Double(surface.energyMax)
        // Leaves some room, so that a flat band does not coincide with the floor.
        energies = PlotRange.widened(shown, by: 0.05)
        bandEnergies = surface.sheets.isEmpty ? nil : shown
        fermiEnergy = surface.fermiEnergy.map(Double.init).flatMap { shown.contains($0) ? $0 : nil }
        pointsPerSide = surface.gridSize

        let floor = Floor(surface)
        corners = floor.corners
        edgeLengths = floor.edgeLengths
        unit = floor.unit
        halfHeight = 0.36
        let names = KPointName.display(surface.regionLabels + Array(repeating: "", count: 4))
        cornerNames = [names[0], names[1], names[3], names[2]]

        let box = energies
        let height = 2 * Double(halfHeight)
        let shape = Shape(floor: floor, pointsPerSide: surface.gridSize) { energy in
            let share = (Double(energy) - box.lowerBound) / (box.upperBound - box.lowerBound)
            return Float((share - 0.5) * height)
        }
        sheets = surface.sheets.map { sheet in
            let points = shape.points(sheet.values)
            let colors = shape.colors(sheet.values, points: points, range: shown)
            return Sheet(name: Self.name(of: sheet), points: points, colors: colors)
        }
    }

    /// The height of an energy above the centre of the box.
    func height(of energy: Double) -> Float {
        let share = (energy - energies.lowerBound) / (energies.upperBound - energies.lowerBound)
        return Float(share - 0.5) * 2 * halfHeight
    }

    private static func check(_ surface: BandSurface) throws {
        let count = surface.gridSize.multipliedReportingOverflow(by: surface.gridSize)
        guard surface.gridSize >= 2, !count.overflow, surface.region.count == 4,
              surface.region.allSatisfy(\.isFinite),
              surface.energyMin.isFinite, surface.energyMax.isFinite, surface.energyMin <= surface.energyMax,
              surface.sheets.allSatisfy({ $0.values.count == count.partialValue && $0.values.allSatisfy(\.isFinite) })
        else { throw Problem(message: "No band surface") }

        let cells = (surface.gridSize - 1) * (surface.gridSize - 1)
        guard surface.sheets.count * cells <= 100_000 else {
            throw Problem(message: "This band surface has too many points to draw")
        }
        let lowest = Double(surface.energyMin)
        let highest = Double(surface.energyMax)
        guard highest - lowest <= BandSurface.maxRenderableEnergySpan,
              max(abs(lowest), abs(highest)) <= BandSurface.maxRenderableEnergyMagnitude else {
            throw Problem(message: "The energies of this band surface are too large to draw")
        }
    }

    /// "Band 3 ↑" from "band 3 (spin up)".
    private static func name(of sheet: BandSurfaceSheet) -> String {
        let text = sheet.label.replacingOccurrences(of: " (spin up)", with: " ↑")
            .replacingOccurrences(of: " (spin down)", with: " ↓")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// The patch of the reciprocal plane under a band surface, laid flat: k₁ runs along x, and k₂ keeps
/// its true angle and length relative to k₁. The longer edge has the length 1.
private struct Floor {
    let first: SIMD2<Float>
    let second: SIMD2<Float>
    let edgeLengths: [Double]
    let unit: String

    init(_ surface: BandSurface) {
        var edges = [surface.region[1] - surface.region[0], surface.region[2] - surface.region[0]]
        if let basis = surface.kBasis, basis.count == 3, basis.allSatisfy(\.isFinite) {
            edges = edges.map { edge in
                let along = edge.x * basis[0]
                let across = edge.y * basis[1]
                return along + across + edge.z * basis[2]
            }
            unit = "Å⁻¹"
        } else {
            unit = "reciprocal lattice units"
        }
        let lengths = edges.map(simd_length)
        edgeLengths = lengths.map(Double.init)
        let longest = max(lengths[0], lengths[1])
        guard longest.isFinite, lengths[0] > longest * 1e-4, lengths[1] > longest * 1e-4 else {
            // Without an area there is no true shape to show.
            first = SIMD2(1, 0)
            second = SIMD2(0, 1)
            return
        }
        let direction = edges[0] / lengths[0]
        let along = simd_dot(direction, edges[1])
        let across = simd_length(edges[1] - direction * along)
        first = SIMD2(lengths[0], 0) / longest
        second = SIMD2(along, max(across, longest * 1e-3)) / longest
    }

    var corners: [SIMD2<Float>] {
        let half = (first + second) / 2
        return [-half, first - half, half, second - half]
    }
}

private struct Shape {
    let floor: Floor
    let pointsPerSide: Int
    let height: (Float) -> Float

    init(floor: Floor, pointsPerSide: Int, height: @escaping (Float) -> Float) {
        self.floor = floor
        self.pointsPerSide = pointsPerSide
        self.height = height
    }

    func points(_ energies: [Float]) -> [SIMD3<Float>] {
        let last = Float(pointsPerSide - 1)
        let start = -(floor.first + floor.second) / 2
        return energies.indices.map { index in
            let s = Float(index % pointsPerSide) / last
            let t = Float(index / pointsPerSide) / last
            let place = start + floor.first * s + floor.second * t
            return SIMD3(place.x, place.y, height(energies[index]))
        }
    }

    /// The colour of the energy, slightly darker where the sheet faces away from the light. The
    /// shading stays weak, so that the colours can still be found on the colour bar.
    func colors(_ energies: [Float], points: [SIMD3<Float>], range: ClosedRange<Double>) -> [UInt8] {
        let light = simd_normalize(SIMD3<Float>(-0.2, -0.65, 0.75))
        let lowest = Float(range.lowerBound)
        let span = Float(range.upperBound - range.lowerBound)
        var colors: [UInt8] = []
        colors.reserveCapacity(energies.count * 3)
        for index in energies.indices {
            let share = span > 0 ? (energies[index] - lowest) / span : 0.5
            let facing = max(0, simd_dot(normal(at: index, points), light))
            let color = Colormap.viridis.rgb(share) * (0.74 + 0.26 * facing) * 255
            colors.append(UInt8(color.x))
            colors.append(UInt8(color.y))
            colors.append(UInt8(color.z))
        }
        return colors
    }

    private func normal(at index: Int, _ points: [SIMD3<Float>]) -> SIMD3<Float> {
        let s = index % pointsPerSide
        let t = index / pointsPerSide
        let left = points[index - min(s, 1)]
        let right = points[index + (s + 1 < pointsPerSide ? 1 : 0)]
        let near = points[index - min(t, 1) * pointsPerSide]
        let far = points[index + (t + 1 < pointsPerSide ? pointsPerSide : 0)]
        let normal = simd_cross(right - left, far - near)
        let length = simd_length(normal)
        return length > 0 ? normal / length : SIMD3(0, 0, 1)
    }
}
