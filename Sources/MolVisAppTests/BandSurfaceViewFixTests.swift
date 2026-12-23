import AppKit
import simd
import XCTest
@testable import MolVisApp

/// What the band surface plot shows: energies grow upwards, nearer parts hide others, the Fermi
/// plane is drawn once and only where it belongs, nothing is cut off, and bad data does no harm.
@MainActor
final class BandSurfaceViewFixTests: XCTestCase {

    // MARK: - Direction of the energy

    func testEnergyGrowsUpwardsInTheBoxAndOnTheColorBar() throws {
        let view = makeView(sheets: [-10, 10])
        let pixels = try PlotPixels(view)
        let low = pixels.places { Self.isShade(of: 0, $0) }
        let high = pixels.places { Self.isShade(of: 1, $0) }
        // The colour bar stands in the right part, the box left of it.
        let bar = Int(Double(pixels.width) * 0.86)
        for part in [{ (x: Int) in x < bar }, { (x: Int) in x >= bar }] {
            let lowRows = low.filter { part($0.x) }.map(\.y)
            let highRows = high.filter { part($0.x) }.map(\.y)
            XCTAssertGreaterThan(lowRows.count, 8)
            XCTAssertGreaterThan(highRows.count, 8)
            XCTAssertLessThan(Self.mean(highRows) + 20, Self.mean(lowRows), "high energies must be above low ones")
        }
    }

    /// Seen from above, the upper sheet hides the lower one, and from below it is the other way round.
    func testNearerSheetHidesTheOther() throws {
        for (elevation, nearer, hidden) in [(Float(65), Float(1), Float(0)), (-65, 0, 1)] {
            let view = makeView(sheets: [-10, 10])
            view.elevationDegrees = elevation
            let pixels = try PlotPixels(view)
            let nearerCount = pixels.places { Self.isShade(of: nearer, $0) }.count
            let hiddenCount = pixels.places { Self.isShade(of: hidden, $0) }.count
            XCTAssertGreaterThan(nearerCount, 5000, "elevation \(elevation)")
            XCTAssertGreaterThan(nearerCount, hiddenCount * 2, "elevation \(elevation)")
        }
    }

    /// A band without dispersion at the lowest energy must not disappear in the floor of the box.
    func testFlatBandAtTheLowestEnergyIsVisible() throws {
        let view = makeView(sheets: [0], range: 0...1)
        let pixels = try PlotPixels(view)
        XCTAssertGreaterThan(pixels.places { Self.isShade(of: 0, $0) }.count, 5000)
    }

    // MARK: - Fermi level

    /// The plane is one translucent quadrilateral: two triangles would show a darker seam. Over any
    /// gray, one layer of the plane makes red exceed green by the same amount.
    func testFermiPlaneIsUniformAndOnlyDrawnBetweenTheBands() throws {
        let color = PlotTheme.light.fermi
        let excess = Float(color.redComponent - color.greenComponent) * 255 * 0.22
        func rednessInTheMiddle(fermiEnergy: Float) throws -> [Float] {
            let view = makeView(sheets: [], range: 0...1, fermiEnergy: fermiEnergy)
            view.elevationDegrees = 80
            let pixels = try PlotPixels(view)
            return pixels.places { _ in true }.compactMap { place in
                guard abs(place.x - 320) < 90, abs(place.y - 240) < 60 else { return nil }
                return pixels[place.x, place.y].x - pixels[place.x, place.y].y
            }
        }
        let inside = try rednessInTheMiddle(fermiEnergy: 0.5)
        XCTAssertEqual(try XCTUnwrap(inside.min()), excess, accuracy: 3)
        XCTAssertEqual(try XCTUnwrap(inside.max()), excess, accuracy: 3)
        XCTAssertEqual(try rednessInTheMiddle(fermiEnergy: 1.5).max(), 0, "above all bands")
    }

    // MARK: - Labels

    func testNothingIsCutOff() throws {
        for size in [CGSize(width: 960, height: 720), CGSize(width: 420, height: 300), CGSize(width: 500, height: 900)] {
            for (azimuth, elevation) in [(Float(30), Float(24)), (120, 5), (200, -40), (-75, 89)] {
                let view = makeView(sheets: [-1234.5, 10], size: size)
                view.azimuthDegrees = azimuth
                view.elevationDegrees = elevation
                XCTAssertTrue(try PlotPixels(view).hasEmptyBorder, "\(size) at \(azimuth)°, \(elevation)°")
            }
        }
    }

    // MARK: - Bad data

    func testMalformedAndExtremeSurfacesShowAMessage() throws {
        var short = makeSurface(sheets: [0], range: 0...1)
        short.sheets[0].values.removeLast()
        var infinite = makeSurface(sheets: [0], range: 0...1)
        infinite.sheets[0].values[3] = .infinity
        // The difference of these energies does not fit into single precision.
        let extreme = makeSurface(sheets: [3e38], range: -3e38...3e38)
        for surface in [short, infinite, extreme] {
            XCTAssertThrowsError(try BandSurfaceModel(surface))
            let view = makeView(sheets: [])
            view.bandSurface = surface
            let written = try PlotPixels(view).places { $0.x < 200 }.count
            XCTAssertGreaterThan(written, 50, "the reason must be readable")
            XCTAssertLessThan(written, 8000)
        }
        // One corner of the patch in the same place as another leaves no area, but bands to show.
        var flat = makeSurface(sheets: [0, 1], range: 0...1)
        flat.region[1] = flat.region[0]
        let view = makeView(sheets: [])
        view.bandSurface = flat
        _ = try PlotPixels(view)
    }

    // MARK: - Direction of view

    func testExportsAndDocumentsKeepTheDirectionOfView() throws {
        var scene = MolVisApp.Scene()
        scene.bandSurfaceOrientation = BandSurfaceOrientation(azimuthDegrees: 42, elevationDegrees: -30)
        let saved = try JSONDecoder().decode(MolVisApp.Scene.self, from: JSONEncoder().encode(scene))
        XCTAssertEqual(saved.bandSurfaceOrientation, scene.bandSurfaceOrientation)
        let old = try JSONDecoder().decode(MolVisApp.Scene.self, from: Data(#"{"title":"x"}"#.utf8))
        XCTAssertNil(old.bandSurfaceOrientation, "older documents do not have one")

        let front = try PlotPixels(makeView(sheets: [-5, 5]))
        let turned = makeView(sheets: [-5, 5])
        turned.azimuthDegrees = 90
        let side = try PlotPixels(turned)
        let changed = side.places { Self.isShade(of: 1, $0) }.count - front.places { Self.isShade(of: 1, $0) }.count
        XCTAssertGreaterThan(abs(changed), 500)
    }

    // MARK: - Helpers

    private func makeSurface(sheets: [Float], range: ClosedRange<Float>? = nil, fermiEnergy: Float? = nil) -> BandSurface {
        let side = 8
        let shown = range ?? (sheets.min() ?? 0)...(sheets.max() ?? 1)
        return BandSurface(
            region: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(1, 1, 0)],
            regionLabels: ["G", "X", "Y", "M"], gridSize: side,
            sheets: sheets.enumerated().map { index, energy in
                BandSurfaceSheet(band: index, spin: 0, label: "band \(index + 1)",
                                 values: [Float](repeating: energy, count: side * side))
            },
            fermiEnergy: fermiEnergy, spinCount: 1, energyMin: shown.lowerBound, energyMax: shown.upperBound)
    }

    private func makeView(sheets: [Float], range: ClosedRange<Float>? = nil, fermiEnergy: Float? = nil,
                          size: CGSize = CGSize(width: 640, height: 480)) -> BandSurfaceView {
        let view = BandSurfaceView(frame: NSRect(origin: .zero, size: size))
        view.bandSurface = makeSurface(sheets: sheets, range: range, fermiEnergy: fermiEnergy)
        return view
    }

    /// Shading multiplies all three channels, so it keeps their ratio.
    private static func isShade(of share: Float, _ pixel: SIMD4<Float>) -> Bool {
        let color = SIMD3(pixel.x, pixel.y, pixel.z)
        guard simd_length(color) > 60 else { return false }
        return simd_dot(simd_normalize(color), simd_normalize(Colormap.viridis.rgb(share))) > 0.997
    }

    private static func mean(_ values: [Int]) -> Double { Double(values.reduce(0, +)) / Double(max(1, values.count)) }
}
