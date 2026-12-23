import AppKit
import Metal
import MetalKit
import simd
import SwiftUI

struct RouteLabelMeasurementKey: Hashable {
    let text: String
    let style: LabelOverlayView.Label.Style
}

/// One viewer window: the document it shows, its camera, and the views around them.
///
/// `state` mirrors what the sidebar edits. A change there reaches `scene` through
/// `syncFromState()`; a new document goes the other way through `installScene`. The extensions
/// next to this file hold the behaviour, one topic per file.
final class MainWindowController: NSObject, World, NSWindowDelegate {
    final class CoordinationCancellationToken: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        func isCancelled() -> Bool {
            lock.lock()
            let value = cancelled
            lock.unlock()
            return value
        }
    }

    internal typealias CoordinationAnalyzerOverride =
        ([Atom], Cell?, Int, Float, @escaping () -> Bool) -> CoordinationAnalysis?

    internal typealias CoordinationDebounceScheduler =
        (TimeInterval, @escaping () -> Void) -> (() -> Void)

    // MARK: - Window

    let window: ViewerWindow
    let shell: ViewerShell
    let viewerToolbar = ViewerToolbar()

    /// Keeps this controller alive until its window closes, and opens further windows.
    weak var owner: ViewerOwner?

    /// Holds exactly one visible layer: the 3D canvas, the linked graphs or the band surface.
    let viewport = NSView()
    let canvas: MetalView
    let labelOverlay = LabelOverlayView(frame: .zero)
    let bandGrapher = BandGrapherView(frame: .zero)
    let dosGrapher = DOSGrapherView(frame: .zero)
    /// Shows `bandGrapher` and `dosGrapher`, side by side when both have data.
    let linkedGraphs: LinkedGraphsView
    let bandSurfaceView = BandSurfaceView(frame: .zero)

    // MARK: - Auxiliary windows

    // The views exist from the start; each window is made when it is first shown.
    let atomTable = AtomTableView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
    let neighborTable = NeighborTableView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
    let polyhedronTable = PolyhedronTableView(frame: NSRect(x: 0, y: 0, width: 760, height: 480))
    let comparisonPanel = ComparisonPanelView(frame: NSRect(x: 0, y: 0, width: 420, height: 380))
    let xrdGrapher = PowderXRDGrapherView(frame: .zero)
    var framePlotsView: FrameMetricsPlotView?

    var atomTableWindow: NSWindow?
    var neighborTableWindow: NSWindow?
    var polyhedronTableWindow: NSWindow?
    var comparisonWindow: NSWindow?
    var xrdWindow: NSWindow?
    var framePlotsWindow: NSWindow?

    // MARK: - Document

    /// The file the user opened: a structure, or a state or project saved by this app. The window
    /// is named after it. nil in an empty viewer.
    var documentURL: URL?

    /// The structure file behind `scene` and the format it was read with, so that single animation
    /// frames can be read again. nil in an empty viewer and for a project.
    var sourceURL: URL?
    var forcedFormat: ParseFormat?
    var fileWatcher: FileWatcher?

    /// The plots requested on the command line. Kept so that they survive a change of frame and
    /// a revert.
    var electronicStructureFlags = ElectronicStructureFlags()

    /// The cell setting chosen in the structure tools. A newly opened file starts with `.input`.
    var currentCellRepresentation: CellRepresentation = .input

    var scene: Scene {
        didSet {
            renderer?.scene = scene
            renderer2D?.scene = scene
            if Self.reciprocalGeometryChanged(from: oldValue, to: scene) {
                bzEpoch += 1
                bzEditCache = BZEditCache()
            }
            invalidateRouteLabelMeasurementCache()
        }
    }

    // MARK: - Rendering

    let device: MTLDevice?

    /// nil without a Metal device, or if the shaders do not compile. The window still opens then;
    /// only the 3D canvas stays blank.
    let renderer: Renderer?
    lazy var renderer2D: Renderer2D? = device.flatMap { try? Renderer2D(device: $0) }

    var camera = Camera() {
        didSet {
            // The mouse handlers of MetalView set the camera directly, so the reciprocal hover
            // has to be dropped here.
            clearReciprocalHover()
            canvas.invalidateReciprocalAccessibilityFocus()
        }
    }

    /// Up to three saved views. They belong to the open document, not to the scene.
    var cameraBookmarks: [CameraBookmark?] = Array(repeating: nil, count: CameraBookmark.slotCount)

    /// The renderer has a fixed block of light sources.
    internal static let maxSceneLights = 6

    /// Test-only count of render requests, including ordinary scene redraws.
    var renderRequestCount = 0

    // MARK: - Sidebar state

    let state = SideBarState()

    /// Set while `syncFromState()` runs, because the mirrored values it writes call it again.
    var isSyncingState = false

    /// Set while `reloadFrame` writes `state.frameIndex`, for the same reason.
    var isReloadingFrame = false

    /// Last-seen `state.routeGeneration`. It changes when the whole route is replaced, and then a
    /// selected node no longer means anything. Editing one node leaves it unchanged.
    var lastRouteGeneration = -1

    /// Last selection sent to the atom table, to avoid sending it again and calling back.
    var lastSyncedSelection: [Int] = []

    /// What the band surface was last built from, to skip the work when nothing changed.
    var lastBandSurfaceBuildKey: (selection: Set<Int>, content: UInt64)?

    /// The atoms and criteria behind `scene.hbondPairs`. Finding hydrogen bonds is slow, so it is
    /// repeated only when this changes. nil after a new scene.
    var lastHbondFingerprint: HbondFingerprint?

    // MARK: - Region integration

    var hasComputedRegion = false
    var lastRegionShape: RegionShape = .box
    var lastRegionCenter: SIMD3<Float> = .zero
    var lastRegionHalfExtents = SIMD3<Float>(2, 2, 2)
    var lastRegionRadius: Float = 2

    // MARK: - Editing

    /// Set while an edit is committed or undone. A callback that changes the scene in between
    /// would silently discard the edit.
    var isCommittingEdit = false

    /// Why undo is off for coordinate edits of a large structure, or nil if it is on.
    var coordinateUndoDisabledReason: String?

    /// Why the last edit in the atom table was refused.
    var lastEditRejectionReason: String?

    // MARK: - Coordination, neighbours and polyhedra

    // Derived from the displayed atoms, and dropped whenever these change.
    var coordinationAnalysis: CoordinationAnalysis?
    /// The only coordination numbers that the renderers read, complete for the displayed atoms.
    var installedCoordinationNumbers: [Int] = []
    var polyhedronMetrics: [PolyhedronMetrics]?

    var lastCoordinationEnabled = false
    var lastCoordinationScale = CoordinationAnalyzer.defaultRadiusScale
    var lastCoordinationDelegateIs2D: Bool?

    var coordinationWorkItem: DispatchWorkItem?
    var coordinationCancellationToken: CoordinationCancellationToken?
    var coordinationDebounceCancellation: (() -> Void)?
    var coordinationGeneration = 0

    var polyhedronWorkItem: DispatchWorkItem?
    var polyhedronCancellationToken: CoordinationCancellationToken?
    var polyhedronGeneration = 0

    /// Test seam for deterministic async integration tests: replaces the analysis itself.
    internal var coordinationAnalyzerOverride: CoordinationAnalyzerOverride?
    /// Called on the main thread after a result is installed or found to be unavailable.
    internal var coordinationAnalysisDidUpdate: (() -> Void)?
    internal var polyhedronAnalysisDidUpdate: (() -> Void)?
    /// Delays a recomputation while the radius scale is being dragged. Tests replace it.
    internal var coordinationDebounceScheduler: CoordinationDebounceScheduler = { delay, action in
        let item = DispatchWorkItem(block: action)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }

    // Test counters for updates of the renderer and the table. Ordinary redraws do not count.
    var coordinationRendererUpdateCount = 0
    var coordinationTableUpdateCount = 0
    var coordinationFullTableRefreshCount = 0

    // MARK: - Other background analysis

    // Every request raises its generation and cancels the token of the one before it, so that a
    // late result cannot replace a newer one.
    var distributionAnalysis: DistributionAnalysis?
    var distributionWorkItem: DispatchWorkItem?
    var distributionCancellationToken: CoordinationCancellationToken?
    var distributionGeneration = 0

    var comparisonResult: StructureComparisonResult?
    var comparisonReferenceTitle: String?
    var comparisonWorkItem: DispatchWorkItem?
    var comparisonCancellationToken: CoordinationCancellationToken?
    var comparisonGeneration = 0

    var xrdWorkItem: DispatchWorkItem?
    var xrdCancellationToken: CoordinationCancellationToken?
    var xrdDebounceCancellation: (() -> Void)?
    var xrdGeneration = 0

    // MARK: - Animation

    /// Repeats during playback. `startPlayback` makes it and `stopPlayback` ends it.
    var playTimer: Timer?

    /// Raised by every load, so that a slow one cannot replace a newer one.
    var loadGeneration = 0

    var animationDataCancellationToken: CoordinationCancellationToken?
    var animationDataGeneration = 0
    /// The document that the thumbnails and metrics were last built for.
    var lastAnimationDataKey: (url: URL, count: Int)?
    /// The frames moved to a common centre while `state.alignTrajectory` is on, else nil.
    var alignedFrames: [Scene]?

    // MARK: - Reciprocal space

    /// The Brillouin zone of the k-path editor. Building it is expensive, so it is kept until a
    /// new cell arrives, which raises `bzEpoch`. A failed build is kept too. Epoch -1 is empty.
    struct BZEditCache {
        var epoch: Int = -1
        var bz: BrillouinZone?
        var candidates: [BZCandidate] = []
    }

    var bzEditCache = BZEditCache()
    var bzEpoch = 0
    /// Test-only count of actual builds.
    internal var bzBuildCount = 0

    // The view before the k-path editor opened, restored when it closes.
    var reciprocalStructureCamera: Camera?
    var reciprocalStructureDisplayMode: DisplayMode?
    var reciprocalStructureShowBZ: Bool?
    var reciprocalStructureOrthographic: Bool?
    var lastEditKPathOnBZ = false

    var reciprocalHoverCandidate: BZCandidate?
    var reciprocalHoverCursor: SIMD2<Float>?
    var reciprocalEditorFrameCount = 0

    /// Kept next to the optional renderer, so that labels are right without Metal too.
    var selectedRouteNodeIndex: Int?

    /// A route has at most 1024 nodes, each with one style more when it is selected.
    static let routeLabelMeasurementCacheCapacity = 2048
    var routeLabelMeasurementCache: [RouteLabelMeasurementKey: CGSize] = [:]
    var routeLabelTextSignature: [String]?
    /// Test-only count of actual text measurements.
    var routeLabelMeasurementCount = 0

    // MARK: - Life cycle

    /// Builds the window for `scene`. Tests pass `showWindow: false`: closing a visible window
    /// leaves an animation behind that can crash a later test.
    init(scene: Scene, showWindow: Bool = true) {
        self.scene = scene
        let device = MTLCreateSystemDefaultDevice()
        self.device = device
        renderer = Self.makeRenderer(device: device)
        canvas = MetalView(frame: .zero, device: device)
        linkedGraphs = LinkedGraphsView(frame: .zero, bandView: bandGrapher, dosView: dosGrapher,
                                        band: nil, dos: nil, bandPresent: false, dosPresent: false)
        shell = ViewerShell(sidebar: NSHostingView(rootView: SideBar(state: state)), viewport: viewport)
        window = ViewerWindow(content: shell)
        super.init()

        renderer?.scene = scene
        // Mirror the scene before `onChange` is connected. Every assignment calls it, so the
        // defaults of the sidebar would otherwise be pushed into the scene.
        state.syncFromScene(scene)
        mirrorTier1AppearanceToState(from: scene)
        state.syncCameraBookmarkSlots(cameraBookmarks)
        installWindow()
        installViewport()
        connectViews()
        installPlotData(from: scene)
        lastRouteGeneration = state.routeGeneration
        renderer?.currentCamera = camera
        refreshDelegate()
        applyCameraForNewSceneIfNeeded()
        documentDidChange()
        if showWindow { present() }
    }

    deinit {
        // Only cancel here: there is no window left to update.
        cancelBackgroundWork()
        stopPlayback()
    }

    private static func makeRenderer(device: MTLDevice?) -> Renderer? {
        guard let device else {
            Console.error("no Metal device; 3D canvas disabled")
            return nil
        }
        do {
            return try Renderer(device: device)
        } catch {
            Console.error("Metal renderer unavailable (\(error)); 3D canvas disabled")
            return nil
        }
    }
}
