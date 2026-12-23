import simd
import XCTest
@testable import MolVisApp

/// Reference images for the main render paths.
final class SnapshotTests: Snapshotter {
    private func load(_ name: String) throws -> MolVisApp.Scene {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
        return Scene(loaded: try Parser.load(fixtures.appendingPathComponent(name)))
    }

    func testStructureSnapshots() throws {
        try assertSnapshot(try load("si110.xsf"), name: "crystal-ball-stick")

        var molecule = try load("h2o.xyz")
        molecule.displayMode = .spaceFill
        try assertSnapshot(molecule, name: "molecule-space-fill")

        var flat = try load("mol-urea2D.xsf")
        flat.displayMode = .ballStick2D
        try assertSnapshot(flat, name: "molecule-2d")

        var styled = try load("zns_like.xsf").widenSuperCell(SuperCell(n1: 2, n2: 2, n3: 1))
        styled.unicolorBonds = true
        styled.cellRodsEnabled = true
        styled.opacity = 0.5
        styled.depthCueingStrength = 0.5
        styled.backgroundType = .gradient_top
        try assertSnapshot(styled, name: "crystal-translucent-styled")

        // Bonds in two colors, and copies of the atoms on all faces of the cell.
        var crystal = try load("crystal_ZnS.r1").withBondFactor(1.2)
        crystal.showCellFrame = true
        try assertSnapshot(crystal, camera: view(center: SIMD3(2.71, 2.71, 2.71), distance: 8.5),
                           name: "crystal-boundary-atoms")

        crystal.lights = [SceneLightSource(azimuth: 180, elevation: 20, colorHex: "#FF6040"),
                          SceneLightSource(azimuth: 0, elevation: 20, colorHex: "#4080FF"),
                          SceneLightSource(azimuth: 90, elevation: 60, intensity: 0.5)]
        try assertSnapshot(crystal, camera: view(center: SIMD3(2.71, 2.71, 2.71), distance: 8.5), name: "crystal-lights")

        var packed = try load("crystal_urea.r1")
        packed.displayMode = .spaceFill
        packed.aoStrength = 0.5
        packed.shadowStrength = 0.5
        try assertSnapshot(packed, camera: view(center: SIMD3(2.8, 2.8, 2.35), distance: 9), name: "crystal-shading")
    }

    /// A view that does not depend on the default framing.
    private func view(center: SIMD3<Float>, distance: Float) -> Camera {
        var camera = Camera()
        camera.center = center
        camera.distance = distance
        camera.rotation = simd_quatf(angle: 0.5, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: -0.35, axis: SIMD3(1, 0, 0))
        return camera
    }

    func testVolumeAndReciprocalSnapshots() throws {
        var surface = try load("N2O.cube")
        surface.showIsoSurface = true
        surface.isoLevel = 0.05
        try assertSnapshot(surface, name: "isosurface")

        var zone = try load("crystal_mgo.r1")
        zone.showBrillouinZone = true
        zone.showStructure = false
        try assertSnapshot(zone, name: "brillouin-zone")
    }

    /// A change the size of one small atom must not slip through the tolerance.
    func testComparisonNoticesSmallChanges() {
        let count = Self.width * Self.height * 4
        let reference = [UInt8](repeating: 200, count: count)
        var noisy = reference
        for index in noisy.indices { noisy[index] = UInt8(200 + index % 20) }
        XCTAssertEqual(Self.differingShare(reference, noisy), 0)

        var changed = reference
        for y in 0..<20 { for x in 0..<20 { changed[(y * Self.width + x) * 4] = 100 } }
        XCTAssertGreaterThan(Self.differingShare(reference, changed), Self.allowedShare)
        XCTAssertEqual(Self.differingShare(reference, []), 1)
    }
}
