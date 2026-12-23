import AppKit
import SwiftUI
import XCTest

@testable import MolVisApp

/// The inspector: number entry, what each document gets to see, and the logic
/// behind the light list and the k-path editor.
final class InspectorTests: XCTestCase {
    // MARK: Numbers

    func testNumberTextTakesPointAndCommaAndShowsPoint() {
        let accepted: [(String, Double)] = [
            ("5.43", 5.43), ("5,43", 5.43), ("0,35", 0.35), ("-12.5", -12.5), (" 7 ", 7),
            ("1e-3", 0.001), ("1,5E2", 150), ("\u{2212}2", -2), ("\u{FF0C}5", 0.5),
        ]
        for (text, value) in accepted { XCTAssertEqual(DecimalFormat.value(of: text), value, text) }
        for text in ["", " ", "abc", "1.2.3", "1,234.5", "5 4", "nan", "inf", "0x10", "1e999"] {
            XCTAssertNil(DecimalFormat.value(of: text), text)
        }
        XCTAssertEqual(DecimalFormat.decimals(2).string(Float(0.35)), "0.35")
        XCTAssertEqual(DecimalFormat.decimals(2).string(Float(5.4309)), "5.4309", "a finer value stays visible")
        XCTAssertEqual(DecimalFormat.fixed(2).string(-0.001), "0.00")
        XCTAssertEqual(DecimalFormat.decimals(5).string(0.00001), "0.00001", "readable without an exponent")
        XCTAssertEqual(DecimalFormat.significant(4).string(0.00012345), "0.0001234")
        XCTAssertEqual(DecimalFormat.fixed(2).string(Double.nan), "\u{2014}")
    }

    /// With a decimal comma in the system settings, 5.43 used to become 543.
    @MainActor
    func testNumberFieldCommitsWhatWasTypedInEveryLocale() throws {
        for identifier in ["zh_Hans_FR", "de_DE", "en_US"] {
            let model = NumberModel()
            let field = try TypingHarness(NumberFieldHost(model: model)
                .environment(\.locale, Locale(identifier: identifier)))

            field.type("5.43", then: .pressReturn)
            XCTAssertEqual(model.value, 5.43, identifier)
            field.type("0,35", then: .leaveField)
            XCTAssertEqual(model.value, 0.35, identifier)
            XCTAssertEqual(field.text, "0.35", identifier)

            field.type("12.x", then: .pressReturn)
            XCTAssertEqual(model.value, 0.35, "garbage keeps the value (\(identifier))")
            XCTAssertEqual(field.text, "0.35", identifier)
            field.type("8", then: .pressEscape)
            field.leave()
            XCTAssertEqual(model.value, 0.35, "Escape drops the text (\(identifier))")

            field.type("250", then: .pressReturn)
            XCTAssertEqual(model.value, 100, "limited to the range (\(identifier))")
            let writes = model.writes
            field.type("100", then: .leaveField)
            XCTAssertEqual(model.writes, writes, "retyping the same number is not a change (\(identifier))")
        }
    }

    // MARK: Summary

    @MainActor
    func testFormulasAreWrittenInTheUsualOrder() throws {
        // Reads the elements from the text and expects the same text back.
        func formula(_ text: String, isMolecule: Bool) -> String {
            var counts: [Int: Int] = [:]
            for match in text.matches(of: #/([A-Z][a-z]?)([0-9]*)/#) {
                counts[ElementTable.atomicNumber(String(match.1)), default: 0] += Int(match.2) ?? 1
            }
            return StructureSummary.formula(counts: counts, isMolecule: isMolecule)
        }
        for text in ["ZnS", "NaCl", "SiO2", "MgO", "CaCO3", "LiFePO4", "MoTe2", "SiC"] {
            XCTAssertEqual(formula(text, isMolecule: false), text)
        }
        for text in ["H2O", "NH3", "SF6", "C2H6O", "CHCl3", "C2H5NO2"] {
            XCTAssertEqual(formula(text, isMolecule: true), text)
        }
        for text in ["CH4N2O", "C6H6"] {   // molecular crystals
            XCTAssertEqual(formula(text, isMolecule: false), text)
        }
        let crystal = try state(of: "Assets/ZnS.xsf")
        XCTAssertEqual(DocumentSubtitle.text(for: crystal.structureSummary), "ZnS · 2 atoms · F-43m (216)")
    }

    // MARK: Sections

    @MainActor
    func testDocumentsGetTheSectionsTheyCanUse() throws {
        let crystal = try state(of: "Assets/ZnS.xsf")
        let molecule = try state(of: "Sources/MolVisAppTests/Fixtures/h2o.xyz")
        let volume = try state(of: "Sources/MolVisAppTests/Fixtures/N2O.cube")
        let bands = try state(of: "Assets/bands.txt")
        let animation = try state(of: "Sources/MolVisAppTests/Fixtures/si.anim_3to1.axsf")

        XCTAssertEqual(InspectorTab.structure.sections(for: molecule), [.summary, .cellTools, .editing, .comparison])
        XCTAssertTrue(InspectorTab.structure.sections(for: crystal).contains(.supercell))
        XCTAssertEqual(InspectorTab.reciprocal.sections(for: crystal), [.brillouinZone, .kPath])
        XCTAssertEqual(InspectorTab.reciprocal.sections(for: molecule), [])
        XCTAssertEqual(InspectorTab.volume.sections(for: volume), [.isosurface, .region, .molecularSurface])
        XCTAssertEqual(volume.isoLevel, volume.isoRange.upperBound / 10, accuracy: 1e-4, "an orbital opens on a visible surface")
        XCTAssertEqual(InspectorTab.analysis.sections(for: bands), [.electronic])
        XCTAssertEqual(InspectorTab.display.sections(for: bands), [])
        XCTAssertEqual(InspectorTab.analysis.sections(for: animation).first, .animation)

        // Every section open, to find controls that do not fit.
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "InspectorTests"))
        defer { defaults.removePersistentDomain(forName: "InspectorTests") }
        for section in InspectorSectionID.allCases { defaults.set(true, forKey: section.rawValue) }
        for (name, state) in [("crystal", crystal), ("molecule", molecule), ("volume", volume), ("bands", bands),
                              ("animation", animation)] {
            state.coordinationEnabled = true
            state.slabEnabled = true
            for tab in InspectorTab.allCases {
                XCTAssertFalse(tab.sections(for: state).isEmpty && tab.missingContent(in: state) == nil,
                               "\(name): the \(tab.title) tab is blank")
                let content = InspectorTabContent(state: state, tab: tab)
                    .font(.system(size: 11)).controlSize(.small).defaultAppStorage(defaults)
                let host = NSHostingView(rootView: content)
                host.sizingOptions = [.minSize]
                XCTAssertLessThanOrEqual(host.fittingSize.width, 240, "\(name): the \(tab.title) tab is too wide")
            }
        }
    }

    // MARK: Editing logic

    func testFirstLightKeepsItsDirectionInTheLightingSettings() {
        let state = SideBarState()
        XCTAssertEqual(state.lightCount, 1)

        var light = state.light(at: 0)
        light.azimuth = 200
        state.setLight(light, at: 0)
        XCTAssertEqual(state.lighting.azimuth, 200)
        XCTAssertTrue(state.lights.isEmpty, "a direction needs no light list")

        light.intensity = 2
        state.setLight(light, at: 0)
        XCTAssertEqual(state.lights, [light], "brightness does")

        for _ in 0..<10 { state.addLight() }
        XCTAssertEqual(state.lightCount, SideBarState.maxLights)
        state.removeLight(at: 0)
        XCTAssertEqual(state.lightCount, SideBarState.maxLights - 1)
    }

    func testIsosurfaceLevelsStartWhereTheyCanBeSeen() throws {
        func firstLevel(_ range: ClosedRange<Float>) -> Float {
            ScalarField(nx: 1, ny: 1, nz: 1, origin: .zero, vec: [], values: [],
                        minValue: range.lowerBound, maxValue: range.upperBound).firstLevel
        }
        XCTAssertEqual(firstLevel(0...63), 31.5)
        XCTAssertEqual(firstLevel(-0.2...0.5), 0.05, "zero would show the noise of an orbital")

        let state = SideBarState()
        state.isoRange = -0.2...0.5
        state.isoLevel = 0.05
        state.addIsoSurfaceSpec()
        XCTAssertEqual(state.isoSurfaces.map(\.signedLevel), [0.05, -0.05], "both lobes, as with the single level")
        state.addIsoSurfaceSpec()
        XCTAssertEqual(state.isoSurfaces.map(\.signedLevel), [0.05, -0.05, -0.025])
        for _ in 0..<10 { state.addIsoSurfaceSpec() }
        XCTAssertEqual(state.isoSurfaces.count, SideBarState.maxIsoSurfaces)

        // A negative level beyond the largest positive value survives saving.
        var scene = Scene()
        scene.scalarField = ScalarField(nx: 2, ny: 2, nz: 2, origin: .zero,
                                        vec: [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)],
                                        values: [-0.5, 0, 0, 0, 0, 0, 0, 0.2], minValue: -0.5, maxValue: 0.2)
        scene.isoSurfaces = [IsoSurfaceSpec(level: 0.4, colorHex: "#FF0000", sign: -1, enabled: true)]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("levels-\(UUID().uuidString).mvis-state")
        defer { try? FileManager.default.removeItem(at: url) }
        try StateStore.save(scene, view: SavedView(), sourceURL: nil, to: url)
        _ = try StateStore.load(into: &scene, from: url)
        XCTAssertEqual(scene.isoSurfaces.map(\.signedLevel), [-0.4])
    }

    func testKPathEditsAreSingleUndoStepsAndKeepTheirGaps() {
        let state = SideBarState()
        let points = (0..<5).map { KPoint(SIMD3(Float($0) / 10, 0, 0), "P\($0)") }
        state.replaceKPath(points: points, breaks: [1], provenance: .userEdited, signature: nil)
        var reports = 0
        state.onChange = { reports += 1 }

        state.updateKPathPoint(at: 2, fractionalCoordinate: points[2].frac, label: "K")
        state.updateKPathPoint(at: 2, fractionalCoordinate: points[2].frac, label: "K")
        XCTAssertEqual(state.kPathUndo.count, 1, "one edit, one step, and none for no change")
        XCTAssertEqual(reports, 1)

        // Removing a point next to the gap after P1 must leave the gap in place.
        state.remove(at: 2)
        XCTAssertEqual(state.kPathPoints.map(\.label), ["P0", "P1", "P3", "P4"])
        XCTAssertEqual(state.kPathBreaks, [1])
        XCTAssertEqual(reports, 2, "points and gaps arrive together")

        state.selectKPathPoint(0)
        state.moveDown(at: 0)
        XCTAssertEqual(state.selectedKPathIndex, 1, "the selection follows the point")

        for _ in 0..<3 { state.undoLast() }
        XCTAssertEqual(state.kPathPoints, points)
        XCTAssertEqual(state.kPathBreaks, [1])
        XCTAssertFalse(state.canUndo)
    }

    // MARK: Tables

    @MainActor
    func testTablesSortFilterAndEditWhatTheyShow() throws {
        let atoms = [(14, 0), (8, 3), (8, 1.6)].map { number, x in
            Atom(coord: SIMD3(Float(x), 0, 0), atomicNumber: number, label: "")
        }
        let cell = Cell(a: SIMD3(10, 0, 0), b: SIMD3(0, 10, 0), c: SIMD3(0, 0, 10))
        let table = AtomTableView(frame: NSRect(x: 0, y: 0, width: 700, height: 400))
        table.update(atoms: atoms, cell: cell, selectedAtoms: [1])
        func atomsMatching(_ filter: String) -> [Int] {
            table.searchField.stringValue = filter
            table.searchChanged(table.searchField)
            return table.filteredAtomIndices
        }

        table.tableView.sortDescriptors = [NSSortDescriptor(key: AtomTableView.colX.rawValue, ascending: false)]
        XCTAssertEqual(table.filteredAtomIndices, [1, 2, 0])
        XCTAssertEqual(table.tableView.selectedRowIndexes, [0], "the selection follows its atom")
        XCTAssertEqual(atomsMatching("o x>1,5"), [1, 2])
        XCTAssertEqual(atomsMatching("a<=0.16"), [2, 0])
        XCTAssertEqual(atomsMatching("sphere:0;0;0;1,7"), [2, 0])
        XCTAssertEqual(atomsMatching("x>1.5.2"), [], "a mistyped limit must not look like a result")
        XCTAssertTrue(table.statusField.stringValue.contains("x>1.5.2"))
        XCTAssertEqual(atomsMatching(""), [1, 2, 0])

        var commits: [String] = []
        table.onCommitEdit = { _, _, text in
            commits.append(text)
            return .accepted
        }
        let x = try XCTUnwrap(table.tableView.tableColumn(withIdentifier: AtomTableView.colX))
        for typed in [table.value(atRow: 0, columnIdentifier: AtomTableView.colX), "5,43", "5,4,3"] {
            table.tableView(table.tableView, setObjectValue: typed, for: x, row: 0)
        }
        XCTAssertEqual(commits, ["5.43"], "neither an unchanged cell nor garbage changes an atom")
        XCTAssertNotNil(table.lastRejectionReason)

        let neighbors = NeighborTableView(frame: NSRect(x: 0, y: 0, width: 700, height: 400))
        neighbors.update(analysis: try XCTUnwrap(CoordinationAnalyzer.analyze(atoms: atoms, cell: nil, periodicDim: 0,
                                                                              radiusScale: 1.15)), atoms: atoms)
        neighbors.searchField.stringValue = "src:3"
        neighbors.searchChanged(neighbors.searchField)
        let sources = neighbors.rows.indices.map { neighbors.value(atRow: $0, columnIdentifier: NeighborTableView.colSourceIndex) }
        XCTAssertEqual(sources, ["3"], "the filter counts atoms like the table does")
    }

    // MARK: Helpers

    @MainActor
    private func state(of path: String) throws -> SideBarState {
        let root = URL(fileURLWithPath: #file)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent(path)
        let controller = MainWindowController(scene: Scene(), showWindow: false)
        controller.loadFile(Scene(loaded: try Parser.load(url, as: nil, frameIndex: 0)), from: url, format: nil, frameIndex: 0)
        return controller.state
    }
}

@Observable
private final class NumberModel {
    var value: Float = 1 { didSet { writes += 1 } }
    @ObservationIgnored var writes = 0
}

private struct NumberFieldHost: View {
    @Bindable var model: NumberModel

    var body: some View { NumberField("Length", value: $model.value, in: 0...100) }
}

/// Types into a SwiftUI text field, in a window that is never shown.
@MainActor
private final class TypingHarness {
    enum Ending { case pressReturn, pressEscape, leaveField }

    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
                                  styleMask: [.titled], backing: .buffered, defer: false)
    private let field: NSTextField

    init(_ view: some View) throws {
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        field = try XCTUnwrap(Self.textField(in: host))
    }

    var text: String { field.stringValue }

    func type(_ text: String, then ending: Ending) {
        window.makeFirstResponder(field)
        settle()
        guard let editor = field.currentEditor() as? NSTextView else { return XCTFail("the field cannot be edited") }
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        settle()
        switch ending {
        case .pressReturn: editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        case .pressEscape: editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        case .leaveField: window.makeFirstResponder(nil)
        }
        settle()
    }

    func leave() {
        window.makeFirstResponder(nil)
        settle()
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }

    private static func textField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField { return field }
        return view.subviews.lazy.compactMap(textField(in:)).first
    }
}
