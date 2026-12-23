import XCTest
import simd
@testable import MolVisApp

/// The frames of animated files. Each file is written here, so that the values of
/// every frame are known without another parser.
final class TrajectoryTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("trajectory-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func write(_ text: String, _ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    // MARK: What the files contain

    private let frameCount = 6
    private let symbols = ["Si", "O", "H"]

    private func x(_ atom: Int, _ frame: Int) -> Float { Float(atom) + Float(frame) * 0.25 }
    private func edge(_ frame: Int) -> Float { 5 + Float(frame) * 0.5 }
    private func force(_ atom: Int, _ frame: Int) -> Float { Float(atom + 1) * 0.125 + Float(frame) }

    private func rows(_ frame: Int, extra: String = "") -> [String] {
        symbols.indices.map { "\(symbols[$0])   \(x($0, frame)) 0.5 1.0\(extra)" }
    }

    private func cellRows(_ frame: Int) -> [String] {
        ["\(edge(frame)) 0.0 0.0", "0.0 5.0 0.0", "0.0 0.0 5.0"]
    }

    private func axsf(announced: Int? = nil, list: String = "PRIMCOORD") -> String {
        var lines = ["ANIMSTEPS \(announced ?? frameCount)", "CRYSTAL"]
        for frame in 0..<frameCount {
            lines += ["", "# step", "PRIMVEC \(frame + 1)"] + cellRows(frame) + ["\(list) \(frame + 1)"]
            lines += (list == "PRIMCOORD" ? ["\(symbols.count) 1"] : []) + rows(frame, extra: "  0.1 0.2 0.3")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A variable-cell relaxation. Step 2 prints no forces.
    private func pwo() -> String {
        var lines = ["     Program PWSCF v.6.7 starts", "     lattice parameter (alat)  =  10.0  a.u.",
                     "     number of atoms/cell      =  \(symbols.count)", "     crystal axes: (cart. coord. in units of alat)",
                     "               a(1) = (  1.0 0.0 0.0 )", "               a(2) = (  0.0 1.0 0.0 )",
                     "               a(3) = (  0.0 0.0 1.0 )", ""]
        for frame in 0..<frameCount {
            lines += ["CELL_PARAMETERS (angstrom)"] + cellRows(frame) + ["", "ATOMIC_POSITIONS (angstrom)"]
            lines += rows(frame) + ["", "!    total energy              =     -\(frame + 1).5 Ry", ""]
            if frame == 2 { continue }
            lines += ["     Forces acting on atoms (cartesian axes, Ry/au):", ""]
            lines += symbols.indices.map { "     atom    \($0 + 1) type  1   force =     \(force($0, frame))    0.0    -0.25" }
            lines += ["", "     Total force =     0.5     Total SCF correction =     0.0", ""]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func orca() -> String {
        (0..<frameCount).flatMap { frame in
            ["-----", "CARTESIAN COORDINATES (ANGSTROEM)", "-----"] + rows(frame) + ["", "CARTESIAN COORDINATES (A.U.)", "SCF"]
        }.joined(separator: "\n")
    }

    // MARK: Tests

    func testEveryFrameHoldsWhatWasWritten() throws {
        let files = ["a.axsf": axsf(), "atoms.axsf": axsf(list: "ATOMS"), "b.pwo": pwo(), "c.orca": orca()]
        for (name, text) in files {
            for (prefix, lineEnd) in [("unix-", "\n"), ("windows-", "\r\n")] {
                let url = try write(text.replacingOccurrences(of: "\n", with: lineEnd), prefix + name)
                let reader = try XCTUnwrap(TrajectoryReader(url: url, format: nil), prefix + name)
                XCTAssertEqual(reader.frameCount, frameCount, prefix + name)
                XCTAssertEqual(Parser.frameCount(url), frameCount, prefix + name)
                // Backwards, so that no frame can lean on the one before it.
                for frame in (0..<reader.frameCount).reversed() {
                    try check(try reader.frame(at: frame), frame, prefix + name)
                    try check(try Parser.load(url, frameIndex: frame), frame, prefix + name)
                }
                XCTAssertThrowsError(try reader.frame(at: frameCount))
                XCTAssertThrowsError(try Parser.load(url, frameIndex: frameCount))
            }
        }
    }

    private func check(_ loaded: LoadedScene, _ frame: Int, _ name: String) throws {
        let place = "\(name), frame \(frame)"
        XCTAssertEqual(loaded.atoms.map(\.atomicNumber), [14, 8, 1], place)
        XCTAssertEqual(loaded.atoms.map(\.coord), symbols.indices.map { SIMD3(x($0, frame), 0.5, 1) }, place)
        XCTAssertFalse(loaded.bonds.isEmpty, place)
        XCTAssertEqual(loaded.notices, [], place)
        XCTAssertEqual(loaded.cell?.a, name.hasSuffix("orca") ? nil : SIMD3(edge(frame), 0, 0), place)
        guard name.hasSuffix("pwo") else { return }
        guard frame != 2 else { return XCTAssertNil(loaded.forceSet, place) }
        let forces = try XCTUnwrap(loaded.forceSet, place)
        XCTAssertEqual(loaded.atoms.map { $0.force?.x }, forces.forces.map { Optional($0.x) }, place)
        for atom in symbols.indices {
            XCTAssertEqual(forces.forces[atom].x, force(atom, frame) * ForceParser.ryPerAu_to_eVPerAng, accuracy: 1e-3, place)
        }
        XCTAssertEqual(try XCTUnwrap(forces.totalEnergy), -(Float(frame) + 1.5) * ForceParser.ry_to_eV, accuracy: 1e-3, place)
        XCTAssertEqual(forces.nIterations, frameCount - 1, place)
    }

    func testIncompleteFilesPlayTheFramesTheyHave() throws {
        // An AXSF file that stops early, as a calculation that is still running leaves it.
        let short = try write(axsf(announced: 9), "short.axsf")
        XCTAssertEqual(Parser.frameCount(short), frameCount)
        XCTAssertTrue(try XCTUnwrap(Parser.load(short).notices.first).hasPrefix("Only 6 of 9 frames can be read"))
        for (name, text) in [("cut.axsf", axsf()), ("cut.pwo", pwo()), ("cut.orca", orca())] {
            let start = try XCTUnwrap(text.range(of: rows(frameCount - 1)[1]))
            let url = try write(String(text[..<start.lowerBound]), name)
            let reader = try XCTUnwrap(TrajectoryReader(url: url, format: nil), name)
            // ORCA does not say how many atoms there are.
            XCTAssertEqual(reader.frameCount, name.hasSuffix("orca") ? frameCount : frameCount - 1, name)
            XCTAssertNoThrow(try reader.frame(at: reader.frameCount - 1), name)
        }
    }

    func testAFileThatChangesWhileItIsOpenIsNoticed() throws {
        for (name, text) in [("a.axsf", axsf()), ("b.pwo", pwo()), ("c.orca", orca())] {
            let url = try write(text, name)
            let reader = try XCTUnwrap(TrajectoryReader(url: url, format: nil), name)
            // More frames at the end do no harm.
            try Data((text + text).utf8).write(to: url)
            XCTAssertNoThrow(try reader.frame(at: 3), name)
            let shortened = String(text.prefix(text.count / 3))
            for changed in ["", shortened, "one more line\n" + text] {
                try Data(changed.utf8).write(to: url)
                XCTAssertThrowsError(try reader.frame(at: 4), name) { error in
                    XCTAssertTrue("\(error)".contains("has changed since it was opened"), "\(error)")
                }
            }
        }
    }
}
