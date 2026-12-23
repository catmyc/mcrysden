import AppKit
import simd
import XCTest
@testable import MolVisApp

/// Band structure, density of states, powder diffraction and colour plane plots.
@MainActor
final class PlotTests: XCTestCase {
    private let size = CGSize(width: 640, height: 480)

    // MARK: - Shared parts

    func testTicksAreRoundWithADecimalPoint() {
        let ticks = PlotTicks(from: -3.7, to: 12.2, about: 7)
        XCTAssertEqual(ticks.values, [-2, 0, 2, 4, 6, 8, 10, 12])
        XCTAssertEqual(ticks.values.map(ticks.label).prefix(2), ["−2", "0"])
        let small = PlotTicks(from: 0, to: 0.0023, about: 5)
        XCTAssertEqual(small.values.map(small.label), ["0.0", "0.5", "1.0", "1.5", "2.0"])
        XCTAssertEqual(small.factor, "10⁻³")
        XCTAssertEqual(PlotTicks.number(-1.25, decimals: 2), "−1.25")
        let limits: [(Double, Double)] = [(1, 1), (.nan, 2), (0, .infinity), (1e300, 1.1e300), (5, 4)]
        for (lower, upper) in limits {
            _ = PlotTicks(from: lower, to: upper, about: 5)
        }
    }

    /// The ends of an interrupted path share one mark, and k-points without order make no path.
    func testBandPathNamesItsCorners() throws {
        let path = try XCTUnwrap(BandPath(makeBands()))
        XCTAssertEqual(path.marks.map(\.name), ["L", "Γ", "X", "U|K", "Γ"])
        XCTAssertEqual(path.stretches.count, 2)
        XCTAssertEqual(path.positions[path.stretches[0].upperBound - 1], path.positions[path.stretches[1].lowerBound])
        var mesh = makeBands()
        mesh.isMesh = true
        XCTAssertNil(BandPath(mesh))
        XCTAssertTrue(try XCTUnwrap(BandPlot(mesh)).note.contains("not a path"))
        XCTAssertEqual(KPointName.display(["G", "K1", "SIGMA_0"]), ["Γ", "K_{1}", "Σ_{0}"])
        XCTAssertEqual(KPointName.display(["GAMMA", "G"]), ["Γ", "G"], "G is a point of its own beside Γ")
    }

    func testNothingIsCutOffOrMissingInAnyPlot() throws {
        for size in [CGSize(width: 960, height: 720), CGSize(width: 420, height: 320), CGSize(width: 900, height: 420)] {
            for (name, view) in makePlots(size) {
                let pixels = try PlotPixels(view)
                XCTAssertTrue(pixels.hasEmptyBorder, "\(name) at \(size)")
                let ink = pixels.places { $0.w == 255 && $0.x < 120 && $0.y < 120 && $0.z < 120 }.count
                XCTAssertGreaterThan(ink, 100, "\(name) at \(size) has no text")
            }
        }
    }

    /// Whatever a file contains, a plot shows something and does not stop the app.
    func testPlotsCopeWithBadData() throws {
        let points = [SIMD3<Float>(0, 0, 0), SIMD3(0.5, 0, 0), SIMD3(1, 0, 0)]
        let energies: [[Float]] = [[.nan, .nan, .nan], [1, 1, 1], [.infinity, 2, -.infinity], [3e38, -3e38, 0], []]
        for row in energies {
            let bands = BandStructure(kPoints: points.enumerated().map { index, k in
                BandKPoint(k: k, weight: 1, label: "", energies: row.isEmpty ? [] : [row[index]])
            }, fermiEnergy: .nan, nSpin: 1, kPointsPerSpin: 3)
            let view = BandGrapherView(frame: NSRect(origin: .zero, size: size))
            view.bandStructure = bands
            view.energyWindow = 5...5
            _ = try PlotPixels(view)
            let dos = DensityOfStates(energies: [0, 1, 2], series: [DOSSeries(label: "Total DOS", values: row)], fermiEnergy: .nan)
            let dosView = DOSGrapherView(frame: NSRect(origin: .zero, size: size))
            dosView.densityOfStates = dos
            _ = try PlotPixels(dosView)
            let plane = ColorPlaneView(frame: NSRect(origin: .zero, size: size))
            plane.grid = row.isEmpty ? [] : [row, row]
            _ = try PlotPixels(plane)
        }
        for plot in [BandGrapherView(frame: .zero), DOSGrapherView(frame: .zero), ColorPlaneView(frame: .zero),
                     PowderXRDGrapherView(frame: .zero)] as [PlotView] {
            plot.frame = NSRect(origin: .zero, size: size)
            XCTAssertGreaterThan(try PlotPixels(plot).places { $0.x < 200 }.count, 20, "\(type(of: plot)) says why it is empty")
        }
    }

    // MARK: - Energies

    /// An export without a chosen background used to be empty. Both plots show an energy at the same height.
    func testBandsAndDensityOfStatesShareTheirEnergies() throws {
        let view = makeLinked(size)
        let pixels = try PlotPixels(view)
        let curves = pixels.places { max($0.x, $0.y, $0.z) - min($0.x, $0.y, $0.z) > 100 }
        XCTAssertGreaterThan(curves.filter { $0.x < 380 }.count, 200, "bands")
        XCTAssertGreaterThan(curves.filter { $0.x > 390 }.count, 100, "density of states")
        for energies in [PlotEnergies(), PlotEnergies(window: -2...3, zero: 5)] {
            view.energies = energies
            let place = CGPoint(x: 120, y: 200)
            let energy = try XCTUnwrap(view.bandView.energyAtViewPoint(place))
            XCTAssertEqual(try XCTUnwrap(view.dosView.dataAtViewPoint(place)).energy, energy, accuracy: 1e-3)
        }
    }

    func testPointerReadsTheDensityBetweenTwoSamples() throws {
        let view = DOSGrapherView(frame: NSRect(origin: .zero, size: size))
        view.densityOfStates = DensityOfStates(energies: [0, 1, 4], series: [DOSSeries(label: "Total DOS", values: [0, 2, 8])],
                                               fermiEnergy: nil)
        view.fermiShift = 1
        for y in stride(from: CGFloat(40), to: 400, by: 60) {
            let info = try XCTUnwrap(view.dataAtViewPoint(CGPoint(x: 300, y: y)))
            let isInside = info.energy >= 0 && info.energy <= 4
            XCTAssertEqual(info.dosValue, isInside ? 2 * info.energy : 0, accuracy: 1e-3, "at \(info.energy) eV")
        }
        XCTAssertNil(view.dataAtViewPoint(CGPoint(x: 2, y: 2)))
    }

    /// A saved plot shows the energies of the window, on white unless the user picks a background.
    func testExportLooksLikeTheWindow() throws {
        var scene = MolVisApp.Scene()
        scene.bandStructure = makeBands()
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: output) }
        func export(_ energies: PlotEnergies, _ options: ExportOptions) throws -> PlotPixels {
            try PlotPixels(App.exportScene(scene, camera: nil, to: output, size: size, exportOptions: options, energies: energies))
        }
        let whole = try export(PlotEnergies(), ExportOptions())
        XCTAssertEqual(whole[0, 0], SIMD4(255, 255, 255, 255))
        let part = try export(PlotEnergies(window: 0...1, zero: 0), ExportOptions())
        let isCurve = { (pixel: SIMD4<Float>) in pixel.z > 200 && pixel.x < 90 }
        XCTAssertNotEqual(whole.places(where: isCurve).count, part.places(where: isCurve).count)
        let dark = try export(PlotEnergies(), ExportOptions(backgroundHex: "#202020", transparent: false))
        XCTAssertEqual(dark[0, 0].x, 32, accuracy: 1)
    }

    // MARK: - Diffraction and planes

    /// The profile once was drawn in its own unit, so that it left the plot and hid the indices.
    func testDiffractionProfileIsInPercent() throws {
        let peaks = [(Float(28), Float(1)), (47, 0.5)].map { angle, share in
            XRDPeak(h: 1, k: 1, l: 1, hklLabels: ["1 -1 1"], dSpacing: 3, twoTheta: angle, intensity: share * 4e5,
                    multiplicity: 8, relativeIntensity: share * 100)
        }
        let curve = (0...1200).map { step -> (twoTheta: Float, intensity: Float) in
            let angle = Float(step) * 0.05
            return (angle, peaks.reduce(0) { $0 + $1.intensity * exp(-pow((angle - $1.twoTheta) / 0.8, 2)) })
        }
        let view = PowderXRDGrapherView(frame: NSRect(origin: .zero, size: size))
        view.pattern = XRDPattern(wavelength: 1.5406, peaks: peaks, curve: curve, maxIntensity: 4e5, maxTwoTheta: 60,
                                  sourceDescription: "", unavailableReason: nil)
        let blue = try PlotPixels(view).places { $0.z > 200 && $0.x < 90 }.filter { $0.y > 60 }
        let right = blue.filter { $0.x > 400 }.map(\.y).min() ?? 0
        let left = blue.filter { $0.x < 400 }.map(\.y).min() ?? 0
        let bottom = blue.map(\.y).max() ?? 0
        // The second peak is half as high as the first one.
        XCTAssertEqual(Double(bottom - right) / Double(bottom - left), 0.5, accuracy: 0.03)
    }

    /// The first row lies at the bottom, for the colours and for the lines, as in the 3D view.
    func testColorPlaneHasOneOrientation() throws {
        let view = ColorPlaneView(frame: NSRect(origin: .zero, size: size))
        // One hill near the end of the first row.
        view.grid = (0..<30).map { row in
            (0..<30).map { column in exp(-(pow(Float(column) - 23, 2) + pow(Float(row) - 6, 2)) / 20) }
        }
        view.physicalSpan = [SIMD3(3, 0, 0), SIMD3(0, 3, 0)]
        func middle(_ matches: (SIMD4<Float>) -> Bool) throws -> SIMD2<Double> {
            let places = try PlotPixels(view).places(where: matches).filter { $0.x < 515 }
            XCTAssertGreaterThan(places.count, 20)
            let sum = places.reduce(SIMD2<Double>.zero) { $0 + SIMD2(Double($1.x), Double($1.y)) }
            return sum / Double(places.count)
        }
        let isYellow = { (pixel: SIMD4<Float>) in pixel.x > 170 && pixel.y > 170 && pixel.z < 90 }
        view.contourConfig = ContourConfig(enabled: false, count: 6)
        let hill = try middle(isYellow)
        let plain = try PlotPixels(view)
        XCTAssertGreaterThan(hill.x, 280)
        XCTAssertGreaterThan(hill.y, 260, "low rows are at the bottom")
        view.contourConfig = ContourConfig(enabled: true, count: 4)
        let lined = try PlotPixels(view)
        let lines = plain.places { _ in true }.filter { place in
            place.x < 515 && simd_distance(plain[place.x, place.y], lined[place.x, place.y]) > 30
        }
        let centre = lines.reduce(SIMD2<Double>.zero) { $0 + SIMD2(Double($1.x), Double($1.y)) } / Double(max(1, lines.count))
        XCTAssertLessThan(simd_distance(centre, hill), 12, "the lines surround the hill")
    }

    // MARK: - Helpers

    private func makePlots(_ size: CGSize) -> [(String, NSView)] {
        let frame = NSRect(origin: .zero, size: size)
        let bands = BandGrapherView(frame: frame)
        bands.bandStructure = makeBands()
        let dos = DOSGrapherView(frame: frame)
        dos.densityOfStates = makeDensity()
        let plane = ColorPlaneView(frame: frame)
        plane.grid = (0..<12).map { row in (0..<9).map { Float($0 * row) * 1e-4 - 0.002 } }
        plane.physicalSpan = [SIMD3(4, 0, 0), SIMD3(-2, 5, 0)]
        plane.zLabel = "a rather long name of a charge density difference"
        let diffraction = PowderXRDGrapherView(frame: frame)
        let cell = Cell(a: SIMD3(4.2, 0, 0), b: SIMD3(0, 4.2, 0), c: SIMD3(0, 0, 5.1))
        diffraction.pattern = PowderXRD.analyze(cell: cell, atoms: [Atom(coord: .zero, atomicNumber: 26, label: "Fe")], periodicDim: 3)
        return [("bands", bands), ("density of states", dos), ("both", makeLinked(size)), ("plane", plane),
                ("diffraction", diffraction)]
    }

    private func makeLinked(_ size: CGSize) -> LinkedGraphsView {
        LinkedGraphsView(frame: NSRect(origin: .zero, size: size), bandView: BandGrapherView(frame: .zero),
                         dosView: DOSGrapherView(frame: .zero), band: makeBands(), dos: makeDensity(),
                         bandPresent: true, dosPresent: true)
    }

    /// L - Γ - X - U|K - Γ of a face-centred cubic lattice, two bands and a gap.
    private func makeBands() -> BandStructure {
        let stops: [[(String, SIMD3<Float>)]] = [
            [("L", SIMD3(0.5, 0.5, 0.5)), ("GAMMA", SIMD3(0, 0, 0)), ("X", SIMD3(0, 1, 0)), ("U", SIMD3(0.25, 1, 0.25))],
            [("K", SIMD3(0.75, 0.75, 0)), ("GAMMA", SIMD3(0, 0, 0))]
        ]
        var points: [BandKPoint] = []
        for part in stops {
            for (index, stop) in part.enumerated() {
                let next = index + 1 < part.count ? part[index + 1].1 : stop.1
                for step in 0..<(index + 1 < part.count ? 12 : 1) {
                    let k = stop.1 + (next - stop.1) * (Float(step) / 12)
                    let s = simd_length_squared(k)
                    points.append(BandKPoint(k: k, weight: 1, label: step == 0 ? stop.0 : "", energies: [5 - 3 * s, 6.5 + 2 * s]))
                }
            }
        }
        return BandStructure(kPoints: points, fermiEnergy: 5.4, nSpin: 1, kPointsPerSpin: points.count)
    }

    private func makeDensity() -> DensityOfStates {
        let energies = (0...300).map { Float($0) * 0.05 - 2 }
        let series = [("DOS up", Float(4)), ("DOS down", 5), ("Fe d up", 4), ("Fe d down", 5)].map { name, centre in
            DOSSeries(label: name, values: energies.map { (name.hasPrefix("DOS") ? 3 : 2) * exp(-pow($0 - centre, 2)) })
        }
        return DensityOfStates(energies: energies, series: series, fermiEnergy: 5.4)
    }
}
