import XCTest
import Metal
import simd
import Compression
@testable import MolVisApp

/// Focused tests for true-vector PDF/SVG export. Verifies that the vector
/// overlay (cell frame, BZ, k-path, labels) is present as real vector
/// primitives, the raster layer is unchanged, and the usual export contracts
/// (deterministic output, absurd-size rejection, raster equivalence) hold.
@MainActor
final class VectorExportTests: XCTestCase {

    private func fixtureDirectory() -> URL {
        URL(fileURLWithPath: #file).deletingLastPathComponent()
    }

    private func load(_ name: String) throws -> Scene {
        Scene(loaded: try Parser.load(fixtureDirectory().appendingPathComponent("Fixtures/\(name)")))
    }

    private func camera(dist: Float) -> Camera {
        var c = Camera(); c.distance = dist; return c
    }

    // MARK: - PDF contains vector operators + text-showing operators

    func testVectorFormatsContainRealPrimitives() throws {
        // PDF: raster layer + vector path/text operators.
        do {
            var scene = try load("si110.xsf")
            scene.showAxes = true
            scene.showCellFrame = true
            scene.showBrillouinZone = true
            scene.showStructure = false
            scene.background = "#000000"
            let bz = try XCTUnwrap(BrillouinZone.build(cell: scene.cell!, atoms: scene.baseAtoms))
            let cands = bz.candidates()
            XCTAssertGreaterThanOrEqual(cands.count, 3, "si110 needs >= 3 landmarks for a k-path")
            scene.kPathPoints = Array(cands.prefix(4).map { $0.point })

            let labels = [
                LabelOverlayView.Label(symbol: "Si", x: 100, y: 100, style: .atom),
                LabelOverlayView.Label(symbol: "Gamma", x: 200, y: 200, style: .routeNode),
            ]
            let options = RenderExportOptions(labels: labels)
            let url = try temporaryURL("picture.pdf")
            _ = try TrueVectorExporter.export(scene: scene, camera: camera(dist: 12), to: url,
                                               size: CGSize(width: 400, height: 400), options: options)
            let data = try Data(contentsOf: url)
            let raw = String(data: data, encoding: .isoLatin1) ?? ""
            let streams = Self.decompressPDFStreams(data)

            XCTAssertTrue(raw.contains("/Subtype /Image") || raw.contains("XObject"),
                          "PDF must contain an image XObject for the raster layer")
            XCTAssertTrue(streams.contains(" m ") && streams.contains(" l "),
                          "PDF must contain vector path operators (moveto/lineto)")
            XCTAssertTrue(streams.contains(" Tj ") || streams.contains(" TJ "),
                          "PDF must contain text-showing operators for vector labels")
        }

        // SVG: vector elements + base64 image + vector text labels.
        do {
            var scene = try load("si110.xsf")
            scene.showAxes = true
            scene.showCellFrame = true
            scene.showBrillouinZone = true
            scene.showStructure = false
            scene.background = "#000000"
            let bz = try XCTUnwrap(BrillouinZone.build(cell: scene.cell!, atoms: scene.baseAtoms))
            let cands = bz.candidates()
            scene.kPathPoints = Array(cands.prefix(4).map { $0.point })

            let labels = [LabelOverlayView.Label(symbol: "Si", x: 80, y: 80, style: .atom)]
            let options = RenderExportOptions(labels: labels)
            let url = try temporaryURL("picture.svg")
            _ = try TrueVectorExporter.export(scene: scene, camera: camera(dist: 12), to: url,
                                               size: CGSize(width: 400, height: 400), options: options)
            let svg = try String(contentsOf: url, encoding: .utf8)

            XCTAssertTrue(svg.contains("<image"), "SVG must contain a base64 <image> for the raster layer")
            XCTAssertTrue(svg.contains("<path") || svg.contains("<line") || svg.contains("<polyline"),
                          "SVG must contain vector primitives (path/line/polyline)")
            XCTAssertTrue(svg.contains("<text"), "SVG must contain <text> elements for labels")
        }

        // Graph PDF export is true vector (band route).
        do {
            var scene = try load("si110.xsf")
            scene.background = "#000000"
            let bandKPts = (0..<10).map { BandKPoint(k: SIMD3(Float($0) / 9, 0, 0), weight: 1, label: "k\($0)", energies: [Float($0) * 0.5]) }
            scene.bandStructure = BandStructure(kPoints: bandKPts, fermiEnergy: 2.0, nSpin: 1, kPointsPerSpin: 10)

            let outURL = try temporaryURL("picture.pdf")
            let size = CGSize(width: 400, height: 300)
            let graph = BandGrapherView(frame: NSRect(origin: .zero, size: size))
            _ = try App.exportGraph(graph, configure: { $0.bandStructure = scene.bandStructure },
                                     to: outURL, size: size)

            let data = try Data(contentsOf: outURL)
            let streams = Self.decompressPDFStreams(data)
            XCTAssertTrue(streams.contains(" m ") && streams.contains(" l "),
                          "Graph PDF must contain vector path operators")
            XCTAssertTrue(streams.contains(" Tj ") || streams.contains(" TJ "),
                          "Graph PDF must contain text-showing operators")
        }
    }

    /// A line ends where an atom starts to hide it, also with smoothed edges, in both projections.
    func testAtomsHideLines() throws {
        var scene = MolVisApp.Scene()
        scene.cell = Cell(a: SIMD3(8, 0, 0), b: SIMD3(0, 8, 0), c: SIMD3(0, 0, 8))
        scene.isCrystal = true
        scene.repetitionMode = .asymmetricUnit
        scene.atoms = [Atom(coord: SIMD3(4, 0, 9), atomicNumber: 6, label: "C")]
        scene.displayMode = .spaceFill
        scene.showAxes = false
        let size = CGSize(width: 200, height: 200)
        for (samples, perspective) in [(1, false), (4, false), (1, true), (4, true)] {
            var camera = Camera()
            camera.center = SIMD3(4, 0, 4)
            camera.distance = 40
            camera.perspective = perspective
            let recorder = LineRecorder()
            var renderer: Renderer?
            var options = RenderExportOptions()
            options.msaaSampleCount = samples
            _ = try PngExporter.draw(scene, camera: camera, size: size, options: options, clearColor: nil,
                                     recorder: recorder, reusing: &renderer)
            let lines = recorder.lines()
            XCTAssertEqual(lines.count, 1, "only the cell has lines")
            XCTAssertEqual(lines.first?.color, SIMD3(repeating: 0.75))
            // The atom interrupts the front edge at y = 0, and this edge covers the one behind it.
            // One pixel may remain where another edge ends at a corner.
            let level = (lines.first?.runs ?? []).filter { abs($0[0].y - $0[1].y) < 0.5 && abs($0[0].x - $0[1].x) > 2 }
            let middle = Float(size.width) / 2
            let interrupted = level.filter { abs($0[0].y - middle) < 1 }
            XCTAssertEqual(interrupted.count, 2, "\(samples) samples, perspective \(perspective)")
            // With perspective, the edges at y = 8 lie apart.
            XCTAssertEqual(level.count - interrupted.count, perspective ? 2 : 1)
            let pixelsPerUnit = camera.projectionMatrix(aspect: 1).columns.1.y * middle / (perspective ? 35 : 1)
            let radius = scene.drawnRadius(of: 6) * pixelsPerUnit
            XCTAssertGreaterThan(radius, 3)
            for run in interrupted {
                XCTAssertEqual(min(abs(run[0].x - middle), abs(run[1].x - middle)), radius, accuracy: 1.5)
            }
        }
    }

    /// Pictures from the command line have the labels that a state file switches on. They stand
    /// where the atoms are drawn, also at copies on the border of the cell.
    func testLabelsNeedNoWindow() throws {
        var scene = MolVisApp.Scene()
        scene.cell = Cell(a: SIMD3(4, 0, 0), b: SIMD3(0, 4, 0), c: SIMD3(0, 0, 4))
        scene.isCrystal = true
        scene.atoms = [Atom(coord: SIMD3(0, 2, 2), atomicNumber: 8, label: "O"),
                       Atom(coord: SIMD3(2, 2, 2), atomicNumber: 12, label: "Mg")]
        scene.bonds = Scene.findBonds(scene.atoms, cell: scene.cell, isCrystal: true, periodicDim: 3, factor: 1.05).bonds
        let size = CGSize(width: 400, height: 400)
        XCTAssertEqual(SceneLabels.forPicture(of: scene, camera: nil, size: size).count, 0)
        scene.showLabels = true
        scene.showBondDistances = true
        scene.showScaleIndicator = true
        let labels = SceneLabels.forPicture(of: scene, camera: nil, size: size)
        XCTAssertEqual(labels.filter { $0.style == .atom }.map(\.symbol).sorted(), ["Mg", "O", "O"])
        XCTAssertEqual(labels.filter { $0.style == .bondDistance }.map(\.symbol), ["2.00 Å", "2.00 Å"])
        XCTAssertEqual(labels.filter { $0.style == .scaleIndicator }.count, 1)
        for label in labels {
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(LabelOverlayView.drawingRect(for: label)), label.symbol)
        }
        scene.elementOverrides = [8: ElementOverride(labelOverride: "O2-", fontScale: 2)]
        let own = SceneLabels.forPicture(of: scene, camera: nil, size: size).first { $0.symbol == "O2-" }
        XCTAssertEqual(own?.fontScale, 2)
        scene.showStructure = false
        XCTAssertEqual(SceneLabels.forPicture(of: scene, camera: nil, size: size).map(\.style), [.scaleIndicator])
    }

    // MARK: - PDF stream decompression

    /// Extract and decompress all FlateDecode streams from PDF data, returning
    /// the concatenated decompressed content. Content streams in a PDF are
    /// deflate-compressed, so the raw operators (" m ", " l ", " Tj ") are
    /// only visible after decompression.
    private static func decompressPDFStreams(_ data: Data) -> String {
        var result = ""
        let bytes = [UInt8](data)
        let streamMarker = Array("stream\n".utf8)
        let streamMarkerCR = Array("stream\r\n".utf8)
        let endMarker = Array("endstream".utf8)

        var i = 0
        while i < bytes.count {
            // Look for "stream\n" or "stream\r\n".
            let remaining = bytes.count - i
            let matches: Bool
            if remaining >= streamMarker.count && bytes[i..<i + streamMarker.count].elementsEqual(streamMarker) {
                matches = true
                i += streamMarker.count
            } else if remaining >= streamMarkerCR.count && bytes[i..<i + streamMarkerCR.count].elementsEqual(streamMarkerCR) {
                matches = true
                i += streamMarkerCR.count
            } else {
                matches = false
                i += 1
            }
            if matches {
                // Find the next "endstream".
                var end = i
                while end + endMarker.count <= bytes.count {
                    if bytes[end..<end + endMarker.count].elementsEqual(endMarker) { break }
                    end += 1
                }
                let compressed = Array(bytes[i..<end])
                // PDF FlateDecode streams may be raw deflate or zlib-wrapped.
                // Skip a 2-byte zlib header (0x78 xx) if present.
                let offset = (compressed.count >= 2 && compressed[0] == 0x78) ? 2 : 0
                let payload = Array(compressed[offset...])
                let decompressed: Data = payload.withUnsafeBufferPointer { ptr -> Data in
                    let capacity = max(payload.count * 16, 4096)
                    let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
                    defer { dst.deallocate() }
                    let size = compression_decode_buffer(dst, capacity,
                                                         ptr.baseAddress!, payload.count,
                                                         nil, COMPRESSION_ZLIB)
                    if size > 0 { return Data(bytes: dst, count: size) }
                    return Data()
                }
                if let s = String(data: decompressed, encoding: .ascii) { result += s }
                // Skip past "endstream" so we don't match its trailing "stream".
                i = end + endMarker.count
            }
        }
        return result
    }

    // MARK: - FNV-1a hash (matches Snapshotter)

    private func pixelHash(_ image: CGImage) -> UInt64 {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return 0
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels.reduce(into: UInt64(0xcbf29ce484222325)) { hash, byte in
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
    }

    /// PostScript draws a picture one point wide unless it is told a size. Only a file with a page of its own
    /// may set the size of the page.
    func testPostScriptFillsItsPage() throws {
        for (format, setsPage) in [("eps", false), ("ps", true)] {
            let url = try temporaryURL("picture.\(format)")
            try RasterExporter.export(scene: try load("si110.xsf"), camera: nil, to: url,
                                      size: CGSize(width: 60, height: 40))
            let lines = try String(contentsOf: url, encoding: .ascii).components(separatedBy: "\n")
            let picture = try XCTUnwrap(lines.firstIndex { $0.hasSuffix("colorimage") })
            XCTAssertTrue(lines[..<picture].contains("%%BoundingBox: 0 0 60 40"))
            XCTAssertTrue(lines[..<picture].contains("60 40 scale"), format)
            XCTAssertEqual(lines[..<picture].contains("<< /PageSize [60 40] >> setpagedevice"), setsPage, format)
            XCTAssertEqual(lines[0].contains("EPSF"), !setsPage, format)
            let pixels = lines[(picture + 1)...].prefix { !$0.contains("grestore") }
            XCTAssertEqual(pixels.map(\.count), Array(repeating: 60 * 6, count: 40), format)
        }
    }
}
