import XCTest
import simd
@testable import MolVisApp

/// The colour maps against their published tables, and the contour levels drawn over them.
final class ColormapTests: XCTestCase {

    /// The published colours at 0, 0.2, 0.4, 0.6, 0.8 and 1 (table entries 0, 51, 102, 153, 204
    /// and 255). Only the two ends are anchors, so the four in between test the interpolation.
    func testColormapsMatchThePublishedTables() {
        let published: [(map: Colormap, colors: [UInt32])] = [
            (.viridis, [0x440154, 0x414487, 0x2A788E, 0x22A884, 0x7AD151, 0xFDE725]),
            (.inferno, [0x000004, 0x420A68, 0x932667, 0xDD513A, 0xFCA50A, 0xFCFFA4]),
            (.turbo, [0x30123B, 0x3E9BFE, 0x46F884, 0xE1DD37, 0xF05B12, 0x7A0403]),
            (.gray, [0x000000, 0x333333, 0x666666, 0x999999, 0xCCCCCC, 0xFFFFFF])
        ]
        for (map, colors) in published {
            for (index, hex) in colors.enumerated() {
                let actual = map.rgb8(Float(index) / 5)
                let expected = [Int((hex >> 16) & 0xFF), Int((hex >> 8) & 0xFF), Int(hex & 0xFF)]
                for (value, reference) in zip([Int(actual.0), Int(actual.1), Int(actual.2)], expected) {
                    XCTAssertLessThanOrEqual(abs(value - reference), 3, "\(map) at \(index)/5: \(actual)")
                }
            }
        }
    }

    /// Lightness must rise steadily in the sequential maps, or a grayscale print misleads.
    /// Turbo is a rainbow map and is not expected to do so.
    func testSequentialMapsGetSteadilyLighterAndEveryInputIsSafe() {
        for map in [Colormap.viridis, .inferno, .gray] {
            let lightness = (0...255).map { luminance(map.rgb(Float($0) / 255)) }
            for (darker, lighter) in zip(lightness, lightness.dropFirst()) {
                XCTAssertGreaterThanOrEqual(lighter, darker - 1e-4, "\(map) gets darker")
            }
        }
        for map in Colormap.allCases {
            XCTAssertEqual(map.rgb(-0.5), map.rgb(0))
            XCTAssertEqual(map.rgb(-.infinity), map.rgb(0))
            XCTAssertEqual(map.rgb(.nan), map.rgb(0))
            XCTAssertEqual(map.rgb(1.5), map.rgb(1))
            XCTAssertEqual(map.rgb(.infinity), map.rgb(1))
        }
    }

    /// The GPU only samples a texture that the CPU filled, so both must show the same colours.
    func testColorPlaneTextureUsesTheColormapColors() {
        let grid = Grid2D(cols: 3, rows: 2, origin: .zero, vec: [SIMD3(1, 0, 0), SIMD3(0, 1, 0)],
                          values: [[-2, -1, 0], [1, 2, 3]], minValue: -2, maxValue: 3, ident: "test")
        for map in Colormap.allCases {
            let bytes = Renderer.colorPlaneTextureBytes(grid: grid, colormap: map)
            for (index, value) in grid.values.joined().enumerated() {
                let color = map.rgb8((value + 2) / 5)
                XCTAssertEqual(Array(bytes[(index * 4)..<(index * 4 + 4)]), [color.0, color.1, color.2, 255])
            }
        }
    }

    func testContourLevelsAreRoundAndInsideTheRange() {
        XCTAssertEqual(ContourConfig.levels(min: 0, max: 1, count: 5), [0.2, 0.4, 0.6, 0.8])
        XCTAssertEqual(ContourConfig.levels(min: -0.13, max: 0.31, count: 4), [-0.1, 0, 0.1, 0.2, 0.3])
        XCTAssertEqual(ContourConfig.levels(min: 0, max: 60_000, count: 6), [10_000, 20_000, 30_000, 40_000, 50_000])
        XCTAssertEqual(ContourConfig.levels(min: 1, max: 1, count: 6), [], "constant field")
        XCTAssertEqual(ContourConfig.levels(min: .nan, max: 1, count: 6), [])
        XCTAssertEqual(ContourConfig.levels(min: 0, max: .infinity, count: 6), [])
        XCTAssertEqual(ContourConfig.levels(min: 0, max: 1, count: 1), [])
    }

    private func luminance(_ color: SIMD3<Float>) -> Float {
        func linear(_ value: Float) -> Float {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let red = 0.2126 * linear(color.x)
        let green = 0.7152 * linear(color.y)
        let blue = 0.0722 * linear(color.z)
        return red + green + blue
    }
}
