import XCTest
import BandSurfaceRaster
@testable import MolVisApp

/// Direct boundary tests for the C band-surface rasterizer. The view tests
/// exercise normal geometry; these cases pin the fail-closed behavior for
/// non-finite/huge coordinates that previously reached undefined float-to-int
/// casts inside the C implementation.
final class BandSurfaceRasterTests: XCTestCase {

    /// Draws a sheet of 2 x 2 points in red into 8 x 8 pixels.
    private func rasterizeGrid(_ xyzd: [Float],
                               rgb: [UInt8] = [255, 0, 0, 255, 0, 0, 255, 0, 0, 255, 0, 0]) -> ([UInt8], [Float]) {
        let width = 8, height = 8
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var depth = [Float](repeating: -Float.greatestFiniteMagnitude, count: width * height)
        band_surface_raster_grid(&pixels, &depth, Int32(width), Int32(height), xyzd, rgb, 2)
        return (pixels, depth)
    }

    private func rasterizeQuad(_ xyz: [Float]) -> ([UInt8], [Float]) {
        let width = 8, height = 8
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var depth = [Float](repeating: -Float.greatestFiniteMagnitude, count: width * height)
        xyz.withUnsafeBufferPointer { xyzBuffer in
            pixels.withUnsafeMutableBufferPointer { pixelBuffer in
                depth.withUnsafeMutableBufferPointer { depthBuffer in
                    band_surface_raster_quad_blended(
                        pixelBuffer.baseAddress,
                        depthBuffer.baseAddress,
                        Int32(width), Int32(height),
                        xyzBuffer.baseAddress,
                        1, 0, 0, 0.15, 0)
                }
            }
        }
        return (pixels, depth)
    }

    /// Depth and colour run evenly from corner to corner, and the two triangles of a cell leave no seam.
    func testGridInterpolatesColorAndDepthWithoutHoles() {
        let red: [UInt8] = [0, 0, 0, 200, 0, 0, 0, 0, 0, 200, 0, 0]
        let (pixels, depth) = rasterizeGrid([0, 0, 1, 4, 0, 5, 0, 4, 1, 4, 4, 5], rgb: red)
        for y in 0...4 {
            for x in 0...4 {
                let index = y * 8 + x
                XCTAssertEqual(pixels[index * 4 + 3], 255, "hole at \(x), \(y)")
                XCTAssertEqual(Double(pixels[index * 4]), Double(x) * 50, accuracy: 1)
                XCTAssertEqual(depth[index], 1 + Float(x), accuracy: 1e-4)
            }
        }
        XCTAssertEqual(pixels[(0 * 8 + 5) * 4 + 3], 0, "outside the sheet")
    }

    func testRasterizerRejectsNonFiniteAndExtremeInputs() {
        // Sanity check: a normal sheet must actually rasterize.
        let normal = rasterizeGrid([1, 1, 10, 6, 1, 10, 1, 6, 10, 6, 6, 10])
        XCTAssertTrue(normal.0.contains(255), "a normal sheet must write opaque pixels")

        // A point that is not a number belongs to both triangles, so nothing is drawn.
        let nan = rasterizeGrid([.nan, 1, 10, 6, 1, 10, 1, 6, 10, 6, 6, 10])
        XCTAssertTrue(nan.0.allSatisfy { $0 == 0 })
        XCTAssertTrue(nan.1.allSatisfy { $0 == -Float.greatestFiniteMagnitude })

        // Huge finite coordinates must not overflow the float-to-int bounds.
        let huge = Float.greatestFiniteMagnitude
        let hugeSheet = rasterizeGrid([0, 0, 0, huge, 0, 0, 0, 1, 0, huge, huge, 0])
        XCTAssertTrue(hugeSheet.0.allSatisfy { $0 == 0 })
        XCTAssertTrue(hugeSheet.1.allSatisfy { $0 == -Float.greatestFiniteMagnitude })

        // Same fail-closed guarantee for the translucent-quad path.
        let nanQuad = rasterizeQuad([.nan, 0, 0, 6, 0, 0, 6, 6, 0, 0, 6, 0])
        XCTAssertTrue(nanQuad.0.allSatisfy { $0 == 0 })
        XCTAssertTrue(nanQuad.1.allSatisfy { $0 == -Float.greatestFiniteMagnitude })
    }
}
