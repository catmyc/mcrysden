import Foundation

/// The content of a project file.
struct ProjectBundle: Codable {
    var version = 1
    var scene: Scene
    // Older versions did not write what follows.
    var view: SavedView?
    /// Decides whether the space group can be worked out again. The result itself is not in the file.
    var symmetryInput: SymmetryInputCompleteness?
    /// The version of the app that wrote the file.
    var appVersion: String? = App.appVersion
}

enum ProjectStoreError: Error, LocalizedError, CustomStringConvertible {
    case unsupportedVersion(Int)
    case malformed(String)
    case tooLarge(Int)
    case notSaved(String)

    var description: String {
        switch self {
        case .unsupportedVersion(let version):
            return "Unsupported project version \(version) (expected 1)"
        case .malformed(let reason):
            return "Malformed project file: \(reason)"
        case .tooLarge(let bytes):
            return "The project would have \(bytes / 1_000_000) MB, and more than \(ProjectStore.sizeLimit / 1_000_000) MB "
                + "cannot be opened again. Save the state instead, which only names the structure file."
        case .notSaved(let reason):
            return "The project cannot be saved: \(reason)"
        }
    }
    var errorDescription: String? { description }
}

/// Project files (`.mvis`): the whole scene as JSON, with edited structures and calculated data, and
/// the view.
enum ProjectStore {
    static let sizeLimit = 200 * 1024 * 1024

    static func save(_ scene: Scene, view: SavedView? = nil, to url: URL) throws {
        let project = ProjectBundle(scene: scene, view: view,
                                    symmetryInput: scene.crystalSymmetry?.inputCompleteness)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data: Data
        do {
            data = try encoder.encode(project)
        } catch {
            throw ProjectStoreError.notSaved(StateJSON.describe(error))
        }
        guard data.count <= sizeLimit else { throw ProjectStoreError.tooLarge(data.count) }
        try data.write(to: url, options: .atomic)
    }

    static func load(from url: URL) throws -> Scene {
        try open(url).scene
    }

    static func open(_ url: URL) throws -> ProjectBundle {
        var project: ProjectBundle
        do {
            let text = try readCappedText(url, cap: sizeLimit)
            project = try JSONDecoder().decode(ProjectBundle.self, from: Data(text.utf8))
        } catch let error as ParseError {
            throw ProjectStoreError.malformed(error.reason)
        } catch {
            throw ProjectStoreError.malformed(StateJSON.describe(error))
        }
        guard project.version == 1 else { throw ProjectStoreError.unsupportedVersion(project.version) }
        do {
            try project.scene.checkParts()
            if project.appVersion == nil { project.scene.reorderBandGrids() }
            for setting in SceneSetting.all where !setting.changesAtoms {
                if let value = try setting.save(project.scene) { try setting.load(value, &project.scene) }
            }
            project.view = try project.view.map(StateStore.checked)
        } catch let problem as StateProblem {
            throw ProjectStoreError.malformed(problem.reason)
        }
        project.scene.analyzeSymmetry(of: project.symmetryInput ?? .complete)
        return project
    }

    static func isValidProjectFile(_ url: URL) -> Bool {
        (try? open(url)) != nil
    }
}

private extension Scene {
    /// Checks that the parts fit together as in a scene made by the app. Many places rely on it and
    /// would stop the program at an atom or a value that does not exist.
    func checkParts() throws {
        func require(_ isRight: Bool, _ problem: String) throws {
            guard isRight else { throw StateProblem(problem) }
        }
        try require(max(atoms.count, baseAtoms.count, preslabAtoms.count) <= Self.superCellAtomCap,
                    "it has more than \(Self.superCellAtomCap) atoms")
        try require(Self.bonds(bonds, fit: atoms) && Self.bonds(baseBonds, fit: baseAtoms),
                    "a bond belongs to an atom that does not exist")
        try require(hbondPairs.allSatisfy { pair in
            [pair.donor, pair.hydrogen, pair.acceptor].allSatisfy(atoms.indices.contains)
        }, "a hydrogen bond belongs to an atom that does not exist")
        try require((0...3).contains(periodicDim), "periodicDim must be between 0 and 3")
        try require(min(superCell.n1, superCell.n2, superCell.n3) >= 1 && superCell.total <= Self.superCellAtomCap,
                    "the supercell is not valid")
        let grids = [scalarField].compactMap { $0 } + multiOrbitalFields + (fermiSurface?.bands ?? [])
        try require(grids.allSatisfy(\.isComplete), "a grid does not have the values that its size asks for")
        try require(grid2D?.isComplete != false, "the color plane does not have the values that its size asks for")
        try require(kPathBreaks.allSatisfy { $0 >= 0 && $0 < kPathPoints.count - 1 }, "a gap of the k-path has no next point")
    }

    /// Versions up to 1.2.18 read the values of BXSF files in the wrong order and saved them like that.
    mutating func reorderBandGrids() {
        guard var surface = fermiSurface else { return }
        surface.bands = surface.bands.map { $0.reorderedFromThirdAxisFastest() }
        fermiSurface = surface
        if bandStructure == nil, bandSurface != nil {
            bandSurface = try? BXSFBandSurface.build(from: surface, cell: cell)
        }
    }

    private static func bonds(_ bonds: [Bond], fit atoms: [Atom]) -> Bool {
        bonds.allSatisfy { atoms.indices.contains($0.i) && atoms.indices.contains($0.j) }
    }

    mutating func analyzeSymmetry(of input: SymmetryInputCompleteness) {
        crystalSymmetry = CrystalSymmetryAnalyzer.analyze(cell: cell, atoms: baseAtoms.isEmpty ? atoms : baseAtoms,
                                                          isCrystal: isCrystal, periodicDim: periodicDim,
                                                          inputCompleteness: input)
    }
}

private extension ScalarField {
    var isComplete: Bool {
        guard vec.count == 3, nx > 0, ny > 0, nz > 0 else { return false }
        let (row, rowOverflow) = nx.multipliedReportingOverflow(by: ny)
        let (count, overflow) = row.multipliedReportingOverflow(by: nz)
        return !rowOverflow && !overflow && count == values.count && minValue <= maxValue
    }
}

private extension Grid2D {
    var isComplete: Bool {
        vec.count == 2 && values.count == rows && values.allSatisfy { $0.count == cols } && minValue <= maxValue
    }
}
