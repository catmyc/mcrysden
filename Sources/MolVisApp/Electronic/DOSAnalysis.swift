import Foundation

/// A range of energies without states, in eV.
struct DOSTransitionResult {
    let vbmEstimate: Float
    let cbmEstimate: Float

    var gapWidth: Float { cbmEstimate - vbmEstimate }
}

/// What a density of states says about a material, both spins together. Everything returns nil when
/// the data does not determine the answer.
enum DOSAnalysis {
    // MARK: - Shape

    /// The mean energy of all states, in eV.
    static func bandCenter(_ dos: DensityOfStates) -> Float? {
        let density = total(dos)
        guard let states = integral(dos.energies, density), states > 0,
              let moment = integral(dos.energies, density, { energy, value in energy * value }) else { return nil }
        return Float(moment / states)
    }

    /// The standard deviation of the energies of all states, in eV.
    static func bandWidth(_ dos: DensityOfStates) -> Float? {
        let density = total(dos)
        guard let states = integral(dos.energies, density), states > 0, let center = bandCenter(dos).map(Double.init),
              let moment = integral(dos.energies, density, { energy, value in
                  (energy - center) * (energy - center) * value
              }) else { return nil }
        return Float((moment / states).squareRoot())
    }

    // MARK: - Gap

    /// The range around the Fermi level with fewer than `threshold` states per eV and cell, which has
    /// to lie between states. Empty ranges at other energies are not the gap of the material. Only if
    /// nothing tells the occupation, the widest one counts.
    static func dosGap(_ dos: DensityOfStates, threshold: Float = 0.05) -> DOSTransitionResult? {
        let energies = dos.energies
        let density = total(dos)
        // The density can be per volume, so that even a metal has small numbers.
        let limit = threshold / dos.metadata.cellStateScale
        guard density.count == energies.count, energies.count >= 2, limit > 0 else { return nil }

        var gaps: [DOSTransitionResult] = []
        var start: Float?
        for index in 1..<energies.count {
            let (before, after) = (density[index - 1], density[index])
            guard (before < limit) != (after < limit) else { continue }
            let part = (limit - before) / (after - before)
            let crossing = energies[index - 1] + (energies[index] - energies[index - 1]) * part
            if after < limit {
                start = crossing
            } else if let begin = start {
                gaps.append(DOSTransitionResult(vbmEstimate: begin, cbmEstimate: crossing))
                start = nil
            }
        }
        guard let level = dos.fermiEnergy ?? dos.energyInGap else {
            return gaps.max { $0.gapWidth < $1.gapWidth }
        }
        return gaps.first { $0.vbmEstimate <= level && level <= $0.cbmEstimate }
    }

    // MARK: - Occupied states

    /// The occupied states per cell, which is the number of electrons that the density covers.
    static func occupiedStates(_ dos: DensityOfStates) -> Float? {
        occupied(dos, total(dos))
    }

    /// Electrons with spin up minus electrons with spin down, per cell. That is the moment in μB.
    static func spinMoment(_ dos: DensityOfStates) -> Float? {
        guard let pair = spinPair(of: dos),
              let up = occupied(dos, dos.series[pair.up].values),
              let down = occupied(dos, dos.series[pair.down].values) else { return nil }
        return up - abs(down)
    }

    /// The first series of each spin. Series of single orbitals follow after the total.
    static func spinPair(of dos: DensityOfStates) -> (up: Int, down: Int)? {
        func first(_ names: Set<String>) -> Int? {
            dos.series.firstIndex { series in
                series.label.lowercased().split { !$0.isLetter }.contains { names.contains(String($0)) }
            }
        }
        guard let up = first(["up"]), let down = first(["down", "dw"]) else { return nil }
        return (up, down)
    }

    // MARK: - Helpers

    /// The density of both spins together. Some programs give that of spin down with a minus sign.
    private static func total(_ dos: DensityOfStates) -> [Float] {
        guard let pair = spinPair(of: dos) else { return dos.series.first?.values ?? [] }
        return zip(dos.series[pair.up].values, dos.series[pair.down].values).map { abs($0) + abs($1) }
    }

    private static func occupied(_ dos: DensityOfStates, _ density: [Float]) -> Float? {
        guard let level = dos.fermiEnergy ?? dos.energyInGap else { return nil }
        let states = integral(dos.energies, density, upTo: Double(level))
        return states.map { Float($0) * dos.metadata.cellStateScale }
    }

    /// The integral of a function of energy and density, with the density straight between the samples.
    private static func integral(_ energies: [Float], _ density: [Float], upTo limit: Double = .infinity,
                                 _ function: (Double, Double) -> Double = { _, value in value }) -> Double? {
        guard energies.count == density.count, energies.count >= 2 else { return nil }
        var sum = 0.0
        for index in 1..<energies.count {
            let start = Double(energies[index - 1])
            let width = Double(energies[index]) - start
            guard width > 0, start < limit else { continue }
            let part = min(1, (limit - start) / width)
            let first = Double(density[index - 1])
            let last = first + (Double(density[index]) - first) * part
            sum += (function(start, first) + function(start + width * part, last)) / 2 * width * part
        }
        return sum.isFinite ? sum : nil
    }
}
