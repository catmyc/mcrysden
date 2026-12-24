import XCTest

extension XCTestCase {
    /// A name for a file or folder that this test may write. It lies in a new folder of its own, which is
    /// removed with everything in it when the test ends.
    func temporaryURL(_ name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcrysden-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appendingPathComponent(name)
    }
}
