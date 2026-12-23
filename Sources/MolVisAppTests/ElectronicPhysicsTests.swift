import simd
import XCTest
@testable import MolVisApp

/// The electronic analysis on data with a known answer.
final class ElectronicPhysicsTests: XCTestCase {
    /// Silicon-like bands: an indirect gap of 0.5 eV with the bottom of the conduction band at 85 % of
    /// Γ-X. The curvature needs k-points in Å⁻¹. It once was taken in units of 2π/a, which gave masses
    /// that were wrong by a third, and it was missing where the path starts or turns.
    func testGapAndMassesOfASiliconLikePath() throws {
        for crystal in [true, false] {
            for startsAtGamma in [false, true] {
                let bands = makeSilicon(crystal: crystal, startsAtGamma: startsAtGamma)
                let gap = try XCTUnwrap(BandAnalysis.bandGap(bands))
                XCTAssertEqual(gap.gap, 0.5, accuracy: 1e-3)
                XCTAssertEqual(gap.vbm, 6, accuracy: 1e-4)
                XCTAssertFalse(gap.isDirect)
                XCTAssertFalse(gap.isMetallic)
                // Of the two bands that share the top, the lighter holes count.
                XCTAssertEqual(try XCTUnwrap(BandAnalysis.holeMass(bands, at: gap)), 0.2, accuracy: 0.004)
                XCTAssertEqual(try XCTUnwrap(BandAnalysis.electronMass(bands, at: gap)), 0.92, accuracy: 0.02)
            }
        }
        // Without a lattice the k-points have no length.
        var bands = makeSilicon(crystal: true, startsAtGamma: true)
        bands.cell = nil
        XCTAssertNil(BandAnalysis.electronMass(bands, at: try XCTUnwrap(BandAnalysis.bandGap(bands))))
        XCTAssertEqual(ElectronicAnalysisPresentation.bandReport(bands).rows[5].value, "Unknown lattice")
    }

    func testMetalsAndInsulators() throws {
        func gap(up: [[Float]], down: [[Float]] = []) -> BandGapResult? {
            let points = (up + down).enumerated().map { index, energies in
                BandKPoint(k: SIMD3(Float(index % up.count) / 4, 0, 0), weight: 1, label: "", energies: energies)
            }
            return BandAnalysis.bandGap(BandStructure(kPoints: points, fermiEnergy: 0, nSpin: down.isEmpty ? 1 : 2,
                                                      kPointsPerSpin: up.count))
        }
        let insulating: [[Float]] = [[-1, 2], [-0.5, 1], [-1, 2]]
        let crossing: [[Float]] = [[-1, 2], [0.5, 3], [-1, 2]]
        XCTAssertEqual(try XCTUnwrap(gap(up: insulating)).gap, 1.5, accuracy: 1e-5)
        // One spin with a gap does not make an insulator.
        for result in [gap(up: insulating, down: crossing), gap(up: crossing, down: insulating), gap(up: crossing)] {
            XCTAssertTrue(try XCTUnwrap(result).isMetallic)
            XCTAssertEqual(try XCTUnwrap(result).gap, 0)
        }
        // The gap can lie between bands of different spin.
        let shifted = try XCTUnwrap(gap(up: insulating, down: [[-3, 0.8], [-2, 0.7], [-3, 0.4]]))
        XCTAssertEqual(shifted.gap, 0.9, accuracy: 1e-5)
        XCTAssertFalse(shifted.isDirect)
        // Many programs put the zero of energy on the top of the valence band.
        let touching = try XCTUnwrap(gap(up: [[-1, 2], [0, 1], [-1, 2]]))
        XCTAssertFalse(touching.isMetallic)
        XCTAssertEqual(touching.gap, 1, accuracy: 1e-5)
        XCTAssertTrue(touching.isDirect)
        // Two equivalent k-points share both edges, up to the last printed digit.
        let twice = try XCTUnwrap(gap(up: [[-0.5001, 1], [-1, 2], [-0.5, 1.0001]]))
        XCTAssertTrue(twice.isDirect)
        XCTAssertEqual(twice.vbmKPointIndex, twice.cbmKPointIndex)
        // Graphene has no gap, although no band crosses the Fermi level.
        XCTAssertTrue(try XCTUnwrap(gap(up: [[-1, 1], [0, 0], [-1, 1]])).isMetallic)
        // Without an empty band the gap is unknown.
        XCTAssertNil(gap(up: [[-1], [-0.5]]))
    }

    /// The output of an insulator names the edges of its bands and no Fermi energy. AlN has eight
    /// valence electrons, in four bands.
    func testInsulatorWithoutFermiEnergy() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("Assets/qe_band_surface.out"), encoding: .utf8)
        let bands = try XCTUnwrap(BandParser.parse(text))
        XCTAssertNil(bands.fermiEnergy)
        let gap = try XCTUnwrap(BandAnalysis.bandGap(bands))
        XCTAssertEqual(gap.vbm, -3.5217, accuracy: 1e-4)
        XCTAssertEqual(gap.cbm, -0.5393, accuracy: 1e-4)
        XCTAssertFalse(gap.isMetallic)
        XCTAssertFalse(gap.isDirect, "the top is next to K, the bottom next to Γ")

        // Between the points of a mesh the energies are interpolated, so their curvature has no meaning.
        let path = try BandMeshInterpolator.interpolateAlongPath(bands: bands, path: .defaultPath(lattice: .sc),
                                                                 pointsPerSegment: 12)
        let report = ElectronicAnalysisPresentation.bandReport(path)
        // Γ lies between four points of this mesh, with -0.5393, -0.5393, -0.4786 and -0.4786 eV.
        XCTAssertEqual(report.rows[1].value, "-0.509 eV")
        XCTAssertTrue(report.rows[2].value.hasSuffix("(interpolated)"), report.rows[2].value)
        XCTAssertEqual(report.rows[5].value, "Needs energies along a path")

        let density = try DOSCalculator.make(from: bands)
        XCTAssertEqual(try XCTUnwrap(DOSAnalysis.occupiedStates(density)), 8, accuracy: 0.01)
        // The broadening of 0.1 eV narrows the gap, but it stays the one around the band edges.
        let estimate = try XCTUnwrap(DOSAnalysis.dosGap(density))
        XCTAssertEqual(estimate.vbmEstimate, gap.vbm, accuracy: 0.4)
        XCTAssertEqual(estimate.cbmEstimate, gap.cbm, accuracy: 0.4)

        let surface = try BandSurfaceBuilder.build(bands: bands, region: [.zero, SIMD3(1, 0, 0), SIMD3(0, 1, 0)],
                                                   regionLabels: ["Γ", "Γ", "Γ"], options: BandSurfaceOptions())
        XCTAssertEqual(surface.sheets.map(\.band), [3, 4], "the bands next to the gap")
        XCTAssertEqual(try JSONDecoder().decode(BandStructure.self, from: JSONEncoder().encode(bands)).occupationLimit,
                       bands.occupationLimit)
    }

    func testDensityOfStates() throws {
        let energies = (0...400).map { Float($0) * 0.05 - 10 }
        /// One state per eV and cell between two energies.
        func box(_ lower: Float, _ upper: Float, _ height: Float = 1) -> [Float] {
            energies.map { $0 >= lower && $0 <= upper ? height : 0 }
        }
        func density(_ series: [(String, [Float])], fermi: Float?, volume: Float? = nil) -> DensityOfStates {
            let metadata = DOSMetadata(source: .bandMesh, periodicDim: volume == nil ? 0 : 3, cellMeasureAngstrom: volume)
            return DensityOfStates(energies: energies, series: series.map { DOSSeries(label: $0.0, values: $0.1) },
                                   fermiEnergy: fermi, metadata: metadata)
        }
        // A metal has a density of 1 state/eV in 40 Å³, which is a small number per Å³.
        let metal = density([("Total DOS", box(-5, 5, 1 / 40))], fermi: 0, volume: 40)
        XCTAssertNil(DOSAnalysis.dosGap(metal))
        XCTAssertEqual(try XCTUnwrap(DOSAnalysis.occupiedStates(metal)), 5, accuracy: 0.05)

        // Spin up is occupied for one more eV than spin down. Empty states have no moment.
        let magnet = density([("DOS up", box(-4, 3)), ("DOS down", box(-3, 4)), ("Fe d up", box(-9, 9)),
                              ("Fe d down", box(-1, 9))], fermi: 0)
        XCTAssertEqual(try XCTUnwrap(DOSAnalysis.spinMoment(magnet)), 1, accuracy: 0.03)
        // A gap in one spin channel is no gap of the material.
        XCTAssertNil(DOSAnalysis.dosGap(density([("DOS up", zip(box(-4, -1), box(1, 4)).map(+)),
                                                 ("DOS down", box(-3, 3))], fermi: 0)))
        // Below the lowest band is no gap, and above the highest one it is unknown.
        XCTAssertNil(DOSAnalysis.dosGap(density([("Total DOS", box(-2, 0))], fermi: 2)))
        XCTAssertNil(DOSAnalysis.dosGap(density([("Total DOS", box(-2, 0))], fermi: nil)))
    }

    // MARK: - Helpers

    /// L-Γ-X, or Γ-X alone, in the primitive cell of silicon.
    private func makeSilicon(crystal: Bool, startsAtGamma: Bool) -> BandStructure {
        let a: Float = 5.43
        let cell = Cell(a: SIMD3(-a / 2, 0, a / 2), b: SIMD3(0, a / 2, a / 2), c: SIMD3(-a / 2, a / 2, 0))
        // In units of 2π/a, as Quantum ESPRESSO prints them.
        let reciprocal: [SIMD3<Float>] = [SIMD3(-1, -1, 1), SIMD3(1, 1, 1), SIMD3(-1, 1, -1)]
        let toCrystal = simd_float3x3(reciprocal[0], reciprocal[1], reciprocal[2]).inverse
        let gammaToX = (0...100).map { SIMD3(Float($0) / 100, 0, 0) }
        let toGamma = (0..<50).map { SIMD3<Float>(repeating: 0.5 - Float($0) / 100) }
        let unit = 2 * Float.pi / a
        let halfInverse = BandAnalysis.hbarSquaredOverM0 / 2
        let points = ((startsAtGamma ? [] : toGamma) + gammaToX).map { place -> BandKPoint in
            let k = simd_length(place) * unit
            let fromBottom = simd_distance(place, SIMD3(0.85, 0, 0)) * unit
            let energies = [-6 + halfInverse * k * k, 6 - halfInverse / 0.2 * k * k, 6 - halfInverse / 0.5 * k * k,
                            6.5 + halfInverse / 0.92 * fromBottom * fromBottom]
            return BandKPoint(k: crystal ? toCrystal * place : place, weight: 1, label: "", energies: energies)
        }
        return BandStructure(kPoints: points, fermiEnergy: 6.2, nSpin: 1, reciprocal: reciprocal,
                             kPointsAreCrystal: crystal, kPointsPerSpin: points.count, cell: cell, periodicDim: 3)
    }
}
