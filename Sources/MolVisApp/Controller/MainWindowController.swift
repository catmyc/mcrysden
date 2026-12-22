import AppKit
import Darwin
import Metal
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

struct RouteLabelMeasurementKey: Hashable {
    let text: String
    let style: LabelOverlayView.Label.Style
}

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

    let window: NSWindow

    let split = NSSplitView()

    let sidebar: NSHostingView<SideBar>

    let viewport = NSView()

    let canvas: MetalView

    let labelOverlay: LabelOverlayView

    let bandGrapher: BandGrapherView    // 2D band-structure diagram (shown when bandStructure != nil)

    let dosGrapher: DOSGrapherView      // total/projected DOS graph (shown when densityOfStates != nil)

    let linkedGraphs: LinkedGraphsView   // side-by-side band+DOS container (or single child)

    let bandSurfaceView: BandSurfaceView // 3D band-surface plot (shown when scene.bandSurface != nil)

    /// Electronic-structure display flags carried across GUI re-parses so derived
    /// data (DOS, interpolated bands, band surface) survives frame/revert reloads.
    /// Set by App from the CLI options (--bands/--dos/--band-surf).
    var electronicStructureFlags = ElectronicStructureFlags()

    let xrdGrapher: PowderXRDGrapherView // powder XRD diagram (shown in its own auxiliary window)

    let infoPanel: NSTextView           // measurement/selection readout

    let infoWindow: NSWindow            // pop-out window hosting the readout

    /// Standalone atom table (search field + virtualized table). Owned by the
    /// controller but not installed in any window until `showAtomTable` lazily
    /// creates the auxiliary panel.
    let atomTable = AtomTableView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))

    /// Standalone neighbor table (virtualized). Owned by the controller but not
    /// installed in any window until `showNeighborTable` lazily creates it.
    let neighborTable = NeighborTableView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))

    /// Standalone first-shell polyhedron metrics table. Owned by the controller
    /// but not installed in any window until `showPolyhedronTable` creates it.
    let polyhedronTable = PolyhedronTableView(frame: NSRect(x: 0, y: 0, width: 760, height: 480))

    /// Standalone two-structure comparison panel. Owned by the controller but
    /// not installed in any window until a comparison is loaded.
    let comparisonPanel = ComparisonPanelView(frame: NSRect(x: 0, y: 0, width: 420, height: 380))

    /// Lazily-created, reusable auxiliary window hosting `neighborTable`.
    var neighborTableWindow: NSWindow?

    /// Lazily-created, reusable auxiliary window hosting `polyhedronTable`.
    var polyhedronTableWindow: NSWindow?

    /// Lazily-created, reusable auxiliary window hosting `comparisonPanel`.
    var comparisonWindow: NSWindow?

    /// Runtime-only distribution analysis derived from the coordination result.
    var distributionAnalysis: DistributionAnalysis?

    /// Lazily-created, reusable auxiliary window hosting `atomTable`. nil until the
    /// first `showAtomTable`; repeated calls reuse this same window.
    var atomTableWindow: NSWindow?

    /// Lazily-created, reusable auxiliary window hosting `xrdGrapher`. nil until the
    /// first `showPowderXRD`; repeated calls reuse this same window.
    var xrdWindow: NSWindow?

    /// Last selection synced INTO the atom table — guards against redundant
    /// `setSelectedAtomIndices` work and selection-callback recursion.
    var lastSyncedSelection: [Int] = []

    /// The main Metal renderer. `nil` only if Metal is unavailable (no GPU device or the
    /// shader library fails to compile) — exactly the case `try! Renderer(device:)` used
    /// to trap on. All other render touches guard on this, so the GUI still opens with
    /// graphs/labels/sidebar and only the 3D canvas stays blank (never a hard crash).
    let renderer: Renderer?

    let device: MTLDevice?

    lazy var renderer2D: Renderer2D? = device.flatMap { try? Renderer2D(device: $0) }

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

    var camera = Camera() {
        didSet {
            // Camera mutations can come directly from MetalView orbit/pan/zoom
            // handlers, so invalidate reciprocal hover at the mutation boundary.
            clearReciprocalHover()
            canvas.invalidateReciprocalAccessibilityFocus()
        }
    }

    /// Exactly three optional camera views owned by this document window. These
    /// are runtime state, not Scene fields: they cannot leak through Scene Codable
    /// or UserDefaults and are replaced only when a document is installed.
    var cameraBookmarks: [CameraBookmark?] =
        Array(repeating: nil, count: CameraBookmark.slotCount)

    /// Test-only seam: when true, renderer creation is forced to fail so the graceful
    /// Metal-unavailable path is exercisable without a real GPU-less machine.
    internal static var forceRendererFailure = false

    /// Upper bound on mirrored light sources (XCrySDen parity: 6 lights). The
    /// sidebar cannot exceed it, but the mirror clamps defensively so a restored
    /// or scripted state can never overrun the renderer's fixed light block.
    internal static let maxSceneLights = 6

    let state: SideBarState

    /// Derived coordination data for the currently displayed atom ordering. It
    /// is runtime-only and is discarded whenever the displayed geometry changes.
    var coordinationAnalysis: CoordinationAnalysis? = nil

    /// Test seam for deterministic async integration tests. Production uses the
    /// synchronous engine entry point below; the closure receives a CoW snapshot
    /// and a cancellation predicate owned by this request.
    internal var coordinationAnalyzerOverride: CoordinationAnalyzerOverride?

    /// Called on the main thread after a current result is installed or deemed
    /// unavailable. Tests use this instead of sleeping for implementation timing.
    internal var coordinationAnalysisDidUpdate: (() -> Void)?

    /// Injectable scheduler for the scale debounce. The default keeps exactly one
    /// cancellable main-queue work item pending at a time.
    internal var coordinationDebounceScheduler: CoordinationDebounceScheduler = { delay, action in
        let item = DispatchWorkItem(block: action)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }

    var coordinationWorkItem: DispatchWorkItem?

    var coordinationCancellationToken: CoordinationCancellationToken?

    var coordinationDebounceCancellation: (() -> Void)?

    var coordinationGeneration = 0

    /// Powder XRD debounce + background compute. PowderXRD.analyze is
    /// O(hklLimit³ · atoms · symmetryOps) and can block the main thread for
    /// seconds on large cells, so it is debounced (~0.2 s) and computed on a
    /// global queue; a generation token discards stale completions.
    var xrdWorkItem: DispatchWorkItem?

    var xrdDebounceCancellation: (() -> Void)?

    var xrdGeneration = 0

    var xrdCancellationToken: CoordinationCancellationToken?

    /// Derived first-shell polyhedron metrics (aligned to `scene.atoms`), computed
    /// on a background work item after the coordination result is installed.
    var polyhedronMetrics: [PolyhedronMetrics]? = nil

    var polyhedronWorkItem: DispatchWorkItem?

    var polyhedronGeneration = 0

    /// Lock-backed cancellation token for polyhedron analysis, owned
    /// independently from the coordination token so polyhedron restarts
    /// cannot interfere with coordination and vice-versa.
    var polyhedronCancellationToken: CoordinationCancellationToken?

    /// Test seam mirroring `coordinationAnalysisDidUpdate`.
    internal var polyhedronAnalysisDidUpdate: (() -> Void)?

    /// Runtime-only two-structure comparison: the reference structure loaded by
    /// the user and the last computed result. Never persisted.
    var comparisonResult: StructureComparisonResult?

    var comparisonReferenceTitle: String?

    /// Monotonic generation + cancellation token for the async comparison
    /// workflow. Every new request (open-panel, programmatic) bumps the
    /// generation and cancels the prior token so a stale completion after a
    /// clear / new request / window close / geometry change can never install.
    var comparisonGeneration = 0

    var comparisonCancellationToken: CoordinationCancellationToken?

    /// The background comparison work item, tracked so it can be cancelled.
    var comparisonWorkItem: DispatchWorkItem?

    /// Distribution analysis is derived on a background work item so the main
    /// thread is not blocked by the O(27·n²) RDF enumeration or the
    /// O(n·k²) bond-angle sweep.
    var distributionWorkItem: DispatchWorkItem?

    var distributionGeneration = 0

    var distributionCancellationToken: CoordinationCancellationToken?

    var lastCoordinationEnabled = false

    var lastCoordinationScale = CoordinationAnalyzer.defaultRadiusScale

    /// Identity of the atom set + criteria the currently installed
    /// `scene.hbondPairs` were detected for. H-bond detection is O(n²)-ish, so
    /// it must not rerun on every unrelated sidebar change; it reruns only when
    /// this fingerprint changes. Wholesale scene replacements (file open, frame
    /// reload) reset it to nil so a fresh scene always recomputes.
    var lastHbondFingerprint: HbondFingerprint?

    /// Complete CN data installed for the currently displayed atom ordering.
    /// This is the only CN array consumed by renderers and avoids deriving it on
    /// camera-only renders.
    var installedCoordinationNumbers: [Int] = []

    var lastCoordinationDelegateIs2D: Bool?

    /// Test counters for lifecycle-only renderer/table updates. They deliberately
    /// do not increment from `setNeedsRender()`.
    var coordinationRendererUpdateCount = 0

    var coordinationTableUpdateCount = 0

    var coordinationFullTableRefreshCount = 0

    /// The on-disk source + forced format of the currently-loaded file, kept so
    /// the animation controls can re-parse an arbitrary frame (AXSF animation
    /// is re-decoded frame-by-frame; the parsed LoadedScene is otherwise
    /// single-use). Nil for the empty opening viewer.
    var sourceURL: URL?

    var forcedFormat: ParseFormat?

    /// Monotonic token gating async timeline-thumbnail and frame-metric
    /// generation. A new request bumps the token so a stale background
    /// completion (after a scene/frame reload) can never publish into the
    /// freshly-installed state.
    var animationDataGeneration = 0

    var animationDataCancellationToken: CoordinationCancellationToken?

    /// Cache key (sourceURL + frameCount) for the last thumbnail/metric build,
    /// so re-entrant installScene calls for the same document don't re-decode.
    var lastAnimationDataKey: (url: URL, count: Int)?

    /// Centroid-aligned copy of the loaded frames, cached while
    /// `state.alignTrajectory` is on. nil when alignment is off. Invalidated on
    /// scene/frame reload by `installScene`.
    var alignedFrames: [Scene]?

    /// Window hosting the per-frame metrics plot; nil until first shown.
    var framePlotsWindow: NSWindow?

    /// The plot view inside `framePlotsWindow`, retained so the metric picker can
    /// switch its displayed field without rebuilding the window.
    var framePlotsView: FrameMetricsPlotView?

    /// Runtime-only cell representation for the structure-tools basis transform.
    /// Session-only (not a Scene field); reset to .input on every fresh file open.
    var currentCellRepresentation: CellRepresentation = .input

    /// Editor BZ cache. `BrillouinZone.build` is expensive (cubic in the G-star for
    /// anisotropic cells), so the editor builds at most once per loaded/frame scene and
    /// reuses the result across clicks — including a negative cache of a failed build.
    /// The BZ is fully determined by `cell` + `baseAtoms`; supercell/slab edits preserve
    /// both, so only a file/frame install (which can change the cell) invalidates via
    /// `bzEpoch`. `epoch == -1` marks an unpopulated cache (freshly-built controllers).
    struct BZEditCache {
        var epoch: Int = -1
        var bz: BrillouinZone? = nil
        var candidates: [BZCandidate] = []
    }

    var bzEditCache = BZEditCache()

    var bzEpoch = 0

    /// Test-only count of actual editor BZ builds (cache misses). Lets tests confirm
    /// at-most-once-per-scene construction and invalidation on file/frame install.
    internal var bzBuildCount = 0

    /// Reciprocal edit focus is transient: it is never persisted with the scene.
    var reciprocalStructureCamera: Camera?

    var reciprocalStructureDisplayMode: DisplayMode?

    var reciprocalStructureShowBZ: Bool?

    var reciprocalStructureOrthographic: Bool?

    var lastEditKPathOnBZ = false

    var reciprocalHoverCandidate: BZCandidate?

    var reciprocalHoverCursor: SIMD2<Float>?

    /// Keep this alongside the optional renderer so label styling remains correct
    /// in the Metal-unavailable test path too.
    var selectedRouteNodeIndex: Int?

    /// Route labels are bounded to 1024 nodes, with a separate style entry for
    /// a selected node. Keep the per-controller cache bounded and unsynchronized.
    static let routeLabelMeasurementCacheCapacity = 2048

    var routeLabelMeasurementCache: [RouteLabelMeasurementKey: CGSize] = [:]

    var routeLabelTextSignature: [String]?

    /// Test-only count of actual route text measurements. Cache hits do not
    /// increment this value.
    var routeLabelMeasurementCount = 0

    var reciprocalEditorFrameCount = 0

    /// Test-only count of render requests, including ordinary scene redraws.
    var renderRequestCount = 0

    /// Test-only seam: true while an active file watcher is installed for the
    /// loaded source. Lets tests assert watching starts/loads without a real fs event.
    internal var isWatchingFile: Bool { fileWatchSource != nil }

    /// Test-only seam: true while the reload prompt is visible. Lets tests assert
    /// the prompt is shown after a debounced change without a real fs event.
    internal var isReloadPromptVisible: Bool { reloadPromptWindow != nil }

    /// Monotonic generation counter so out-of-order background drop loads never
    /// overwrite a later-scrubbed or more recent load. Incremented at each
    /// loadFile / loadDroppedFile entry; the capture before async work gates install.
    var loadGeneration = 0

    /// Guards against re-entrant scene mutation during commit/undo so a
    /// lifecycle callback (e.g. coordination update) that touches the scene
    /// cannot silently discard an in-progress edit.
    var isCommittingEdit = false

    /// When non-nil, undo is disabled for coordinate edits (structure too
    /// large). The string explains why; surfaced via the table's editing-
    /// disabled reason when relevant.
    var coordinateUndoDisabledReason: String?

    /// The reason the most recent commit was rejected. Surfaces as the
    /// table's accessibility/status text so invalid input is communicated
    /// beyond a beep.
    var lastEditRejectionReason: String?

    /// Repeating timer driving AXSF playback. Held weakly by the runloop; we
    /// recreate it on Play and invalidate on Pause/stop in `syncFromState`.
    var playTimer: Timer?

    deinit {
        cancelCoordinationRequest()
        cancelPolyhedronRequest()
        cancelXRDRequest()
        cancelAnimationDataRequest()
        // Cancellation-only teardown: do not mutate published UI state or the
        // installed result from deinit (no alive view/window to render into).
        cancelComparisonRequestOnly()
        // Tear down the repeating playback timer and the file watcher (DispatchSource
        // + its POSIX fd + debounce timer). Both helpers are cancellation-only
        // (invalidate/cancel + nil) and touch no published state, so they are safe
        // here; without this, a controller released without a window close (tests with
        // showWindow:false, rapid window replacement) leaks the timer, the source,
        // the fd and the debounce timer forever.
        stopPlayback()
        stopFileWatching()
    }

    // MARK: - File watching

    /// Dispatch source monitoring the loaded source file for disk changes. nil when
    /// no file is loaded or watching was cancelled (e.g. on close / new load).
    var fileWatchSource: DispatchSourceFileSystemObject?

    /// POSIX descriptor backing `fileWatchSource`, tracked so the cancel handler
    /// closes it exactly once (double-close is undefined).
    var fileWatchDescriptor: Int32 = -1

    /// Debounce timer coalescing rapid fs events into a single reload prompt.
    var fileWatchDebounce: Timer?

    /// Floating reload-prompt panel shown over the viewport; nil when hidden.
    var reloadPromptWindow: NSPanel?

    /// Tracks whether the prompt is for a delete (vs. modify) so the message differs.
    var reloadPromptIsDelete = false

    /// Monotonic token so a stale debounce can't prompt after a reload/close.
    var fileWatchToken = 0

    /// Last-seen inode of the watched file; a change means the file was replaced
    /// (atomic write) and we must re-open the descriptor on the new inode.
    var fileWatchInode: UInt64 = 0

    init(scene: Scene, showWindow: Bool = true) {
        self.scene = scene
        let device = MTLCreateSystemDefaultDevice()
        self.device = device
        // Build the renderer defensively: if there is no Metal device or the shader
        // library fails to compile, fall back to a nil renderer rather than `try!`-trapping.
        // The window still opens — graphs, labels, and the sidebar work; only the Metal
        // canvas stays blank. This keeps the headless export path (which constructs its
        // OWN Renderer in PngExporter/RasterExporter) untouched.
        if let device, !MainWindowController.forceRendererFailure {
            do { renderer = try Renderer(device: device) }
            catch { print("[mcrysden] Metal renderer unavailable (\(error)); 3D canvas disabled"); renderer = nil }
        } else {
            if device == nil { print("[mcrysden] no Metal device; 3D canvas disabled") }
            renderer = nil
        }
        renderer?.scene = scene
        let state = SideBarState()
        self.state = state
        // A controller can be constructed directly with an already-loaded
        // scene in tests and in future embedding paths. Mirror that scene
        // before installing onChange, because every @Published assignment is
        // synchronous and would otherwise feed default state back into it.
        state.syncFromScene(scene)
        // Tier-1 appearance mirror for a directly-constructed controller. Static
        // because `self` is not yet fully initialized here; `syncFromScene`
        // above covers the pre-Tier-1 fields the same way.
        MainWindowController.mirrorTier1Appearance(scene, into: state)
        state.syncCameraBookmarkSlots(cameraBookmarks)
        sidebar = NSHostingView(rootView: SideBar(state: state))
        canvas = MetalView(frame: .zero, device: device)
        canvas.autoresizingMask = [.width, .height]
        viewport.addSubview(canvas)
        labelOverlay = LabelOverlayView(frame: .zero)
        canvas.addSubview(labelOverlay)
        labelOverlay.autoresizingMask = [.width, .height]
        bandGrapher = BandGrapherView(frame: .zero)
        dosGrapher = DOSGrapherView(frame: .zero)
        bandSurfaceView = BandSurfaceView(frame: .zero)
        bandSurfaceView.autoresizingMask = [.width, .height]
        bandSurfaceView.isHidden = true
        viewport.addSubview(bandSurfaceView)
        linkedGraphs = LinkedGraphsView(frame: .zero, bandView: bandGrapher, dosView: dosGrapher,
                                        band: nil, dos: nil, bandPresent: false, dosPresent: false)
        linkedGraphs.autoresizingMask = [.width, .height]
        linkedGraphs.isHidden = true
        viewport.addSubview(linkedGraphs)
        xrdGrapher = PowderXRDGrapherView(frame: .zero)
        xrdGrapher.autoresizingMask = [.width, .height]
        let info = NSTextView(frame: .zero)
        info.isEditable = false
        info.isSelectable = true
        info.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        info.backgroundColor = NSColor.windowBackgroundColor
        self.infoPanel = info
        // Pop-out window: a child of the main window so it floats alongside;
        // titled so the user can also move it.  Does not take focus away from
        // the main window.
        // Use a non-activating panel so the readout never steals key-window /
        // focus status from the main viewer — this prevents click event loops
        // Bottom-docked readout panel: sits just under the main window with
        // the standard macOS title-bar buttons (close / miniaturize / zoom)
        // so the user can make it float, hide it, or dismiss it.  The title
        // text and titlebar are hidden so only the buttons show, for a clean
        // docked aesthetic.
        let iw = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 180),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        iw.title = "Selection / Measurement"
        iw.titleVisibility = .visible
        iw.titlebarAppearsTransparent = false
        iw.isReleasedWhenClosed = false
        iw.isOpaque = false
        iw.backgroundColor = NSColor.clear
        iw.hasShadow = true
        // ReadoutView is the visible panel; the transparent scroll view sits
        // inside it so the text scrolls over the rounded backdrop.
        let backdrop = ReadoutView(frame: NSRect(x: 0, y: 0, width: 1100, height: 180))
        let sc = NSScrollView(frame: backdrop.bounds)
        sc.autoresizingMask = [.width, .height]
        sc.hasVerticalScroller = true
        sc.drawsBackground = false
        sc.borderType = .noBorder
        sc.documentView = info
        backdrop.addSubview(sc)
        iw.contentView = backdrop
        self.infoWindow = iw
        let f = CGRect(x: 0, y: 0, width: 1100, height: 750)
        window = NSWindow(contentRect: f, styleMask: [.titled,.closable,.miniaturizable,.resizable], backing: .buffered, defer: false)
        super.init()
        // Set up the window's undo manager for coordinate editing. The Edit
        // menu's Undo/Redo items (target nil) resolve to this manager through
        // the first-responder chain.
        window.undoManager?.levelsOfUndo = 64
        window.undoManager?.groupsByEvent = false
        window.delegate = self
        state.onChange = { [weak self] in self?.syncFromState() }
        state.onRegionChange = { [weak self] in self?.recomputeRegionIntegration() }
        state.onPickBackgroundImage = { [weak self] in self?.pickBackgroundImage() }
        state.onComputeWholeField = { [weak self] in self?.computeWholeFieldIntegration() }
        state.onResetView = { [weak self] in self?.resetView() }
        state.onStandardCrystalView = { [weak self] view in
            self?.alignToStandardCrystalView(view)
        }
        state.onSaveCameraBookmark = { [weak self] slot in
            self?.saveCameraBookmark(at: slot)
        }
        state.onRecallCameraBookmark = { [weak self] slot in
            self?.recallCameraBookmark(at: slot)
        }
        state.onClearCameraBookmark = { [weak self] slot in
            self?.clearCameraBookmark(at: slot)
        }
        state.onExportKPath = { [weak self] path, format in
            guard let self else { return }
            self.exportKPath(self.kPathForExport(path), format)
        }
        state.onImportKPath = { [weak self] in
            guard let self else { return }
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.plainText]
            panel.allowsOtherFileTypes = true
            panel.beginSheetModal(for: self.window) { result in
                guard result == .OK, let url = panel.url else { return }
                do {
                    try self.importKPath(from: url)
                } catch {
                    print("[mcrysden] k-path import failed: \(error)")
                    self.presentImportError(error)
                }
            }
        }
        state.onResetKPath = { [weak self] in self?.resetKPathDefault() }
        state.onSelectKPathNode = { [weak self] index in self?.selectKPathNode(index) }
        state.onShowAtomTable = { [weak self] in self?.showAtomTable() }
        state.onShowNeighborTable = { [weak self] in self?.showNeighborTable() }
        state.onShowPolyhedronTable = { [weak self] in self?.showPolyhedronTable() }
        state.onShowComparison = { [weak self] in self?.chooseComparisonReference() }
        state.onClearComparison = { [weak self] in self?.clearComparison() }
        state.onExportComparisonCSV = { [weak self] in self?.exportComparisonCSV() }
        state.onExportDistributionCSV = { [weak self] dist in
            guard let self else { return }
            self.exportDistributionCSV(dist)
        }
        state.onExportElectronicAnalysisText = { [weak self] report in
            guard let self else { return }
            self.exportElectronicAnalysisText(report.summaryText)
        }
        state.onExportElectronicAnalysisCSV = { [weak self] report in
            guard let self else { return }
            self.exportElectronicAnalysisCSV(report.csv)
        }
        state.onBandSurfaceClosestCount = { [weak self] count in
            guard let self, let mesh = self.scene.bandStructure, mesh.isMesh else { return }
            let keys = BandSurfaceBuilder.closestBands(mesh, count: count,
                                                       bandOffset: self.scene.bandSurface?.bandOffset ?? 0)
            self.state.bandSurfaceBandSelection = Set(keys)
        }
        state.onShowXRDWindow = { [weak self] in self?.showPowderXRD() }
        state.onExportXRDCSV = { [weak self] in self?.exportPowderXRDCSV() }
        state.onSeekToThumbnail = { [weak self] index in
            guard let self else { return }
            self.seekToFrame(index)
        }
        state.onExportFrameMetricsCSV = { [weak self] csv in
            guard let self else { return }
            self.exportFrameMetricsCSV(csv)
        }
        state.onExportAnimation = { [weak self] url in
            guard let self else { return }
            self.exportAnimation(to: url)
        }
        state.onSaveProject = { [weak self] url in
            guard let self else { return }
            self.saveProject(to: url)
        }
        state.onShowFramePlots = { [weak self] in self?.showFramePlots() }
        // Structure-tools callbacks (runtime-only transforms + surface builder).
        state.onApplyBasisTransform = { [weak self] rep in self?.applyBasisTransform(rep) }
        state.onApplyDeformation = { [weak self] in self?.applyDeformation() }
        state.onCutCluster = { [weak self] in self?.cutCluster() }
        state.onBuildSurface = { [weak self] in self?.buildSurfaceCell() }
        state.onSurfaceVacuumChange = { [weak self] in self?.surfaceVacuumDidChange() }
        // Structure-editing callbacks.
        state.onInsertInterstitial = { [weak self] in self?.insertInterstitialFromState() }
        state.onRemoveSelectedAtoms = { [weak self] in self?.removeSelectedAtoms() }
        state.onSubstituteSelected = { [weak self] in self?.substituteSelectedFromState() }
        state.onDisplaceAtoms = { [weak self] in self?.displaceFromState() }
        state.onApplyLattice = { [weak self] in self?.applyLatticeParameters() }
        state.onResetLattice = { [weak self] in self?.resetLatticeParameters() }
        state.onExportStructure = { [weak self] format in self?.exportStructure(format) }
        // Cursor readouts for the electronic-structure graphs. Assigned after
        // super.init so the closures capture a fully-initialized self.
        bandGrapher.onCursor = { [weak self] info in
            guard let self else { return }
            self.linkedGraphs.dosView.linkedCursorEnergy = info?.energy
            self.state.electronicStructureCursorText = info.map {
                String(format: "E = %.3f eV", $0.energy)
            } ?? ""
        }
        dosGrapher.onCursor = { [weak self] info in
            guard let self else { return }
            self.linkedGraphs.bandView.linkedCursorEnergy = info?.energy
            self.state.electronicStructureCursorText = info.map {
                String(format: "E = %.3f eV, DOS = %.3f", $0.energy, $0.dosValue)
            } ?? ""
        }
        // Install electronic-structure data from the initial scene (if constructed
        // directly with band/DOS data, e.g. in tests), so the section shows without
        // an explicit loadFile. Guarded against re-entrancy via isSyncingState.
        let initHasBands = scene.bandStructure != nil
        bandGrapher.bandStructure = scene.bandStructure
        dosGrapher.densityOfStates = scene.densityOfStates
        bandSurfaceView.bandSurface = scene.bandSurface
        if let o = scene.bandSurfaceOrientation {
            bandSurfaceView.azimuthDegrees = o.azimuthDegrees
            bandSurfaceView.elevationDegrees = o.elevationDegrees
        } else {
            // A scene without a persisted orientation must not inherit the previous
            // document's angles: reset to the view defaults.
            bandSurfaceView.azimuthDegrees = 30
            bandSurfaceView.elevationDegrees = 24
        }
        linkedGraphs.bandView.bandStructure = scene.bandStructure
        linkedGraphs.dosView.densityOfStates = scene.densityOfStates
        state.electronicStructureEnabled = initHasBands || scene.densityOfStates != nil || scene.bandSurface != nil
        updateContentVisibility()
        updateElectronicStructureGraphs()
        refreshBandSurfaceBandUI()
        updatePowderXRD()
        atomTable.onSelectionChange = { [weak self] indices in
            guard let self else { return }
            // Map filtered rows back to original displayed indices; keep them
            // sorted + unique and drop anything that isn't a valid atom index.
            let valid = indices.filter { $0 >= 0 && $0 < self.scene.atoms.count }
            let sortedUnique = Array(Set(valid)).sorted()
            // Table rows are sorted, so they cannot represent the pick order required
            // by angle/dihedral measurements. Keep the full linked selection instead
            // of applying the viewport pick cap.
            let selection = sortedUnique
            self.scene.selectedAtoms = selection
            self.scene.measurementResult = nil
            // Distance is order-independent and can be computed from exactly two
            // table-selected atoms. Other measurement modes remain viewport-only.
            if self.scene.measurementMode == .distance, selection.count == 2 {
                self.scene.measurementResult = Scene.computeMeasurement(
                    mode: self.scene.measurementMode,
                    atoms: self.scene.atoms,
                    selected: selection,
                    cell: self.scene.cell,
                    periodicDim: self.scene.periodicDim
                )
            }
            self.lastSyncedSelection = selection
            if !selection.isEmpty {
                self.positionInfoWindow()
                self.showInfoWindow()
            }
            self.setNeedsRender()
        }
        // Coordinate editing in the atom table. The table routes every cell
        // commit here for transactional validation and application; the table
        // itself never mutates a private copy of the atoms.
        atomTable.onCommitEdit = { [weak self] row, columnIdentifier, value in
            guard let self else { return .rejected(reason: "") }
            return self.commitAtomEdit(row: row, columnIdentifier: columnIdentifier, value: value)
        }
        // syncFromScene (above) installed the initial route via replaceKPath, bumping
        // routeGeneration; mirror that so the first real syncFromState does not treat
        // the initial route as a wholesale replacement and clear a nil selection.
        lastRouteGeneration = state.routeGeneration
        canvas.delegate = renderer
        canvas.world = self
        renderer?.currentCamera = camera
        refreshDelegate()
        layoutSplit()
        window.center()
        if showWindow {
            window.makeKeyAndOrderFront(nil)
        }
        applyCameraForNewSceneIfNeeded()
        // The docked readout is shown lazily by toggleLabels the first time a
        // structure is loaded; it isn't needed on the empty opening frame.
    }

    func refreshDelegate() {
        if scene.displayMode.is2D {
            canvas.delegate = renderer2D
            renderer2D?.scene = scene
            renderer2D?.selectedKPathNode = selectedRouteNodeIndex
            if let color = renderer?.background { renderer2D?.background = color }
        } else {
            canvas.delegate = renderer
            renderer2D?.scene = scene
            renderer?.selectedKPathNode = selectedRouteNodeIndex
        }
        let is2D = scene.displayMode.is2D
        if lastCoordinationDelegateIs2D != is2D {
            if is2D {
                renderer2D?.coordinationNumbers = installedCoordinationNumbers
                renderer2D?.showCoordinationColors = !installedCoordinationNumbers.isEmpty
                    && state.showCoordinationColors
            }
            lastCoordinationDelegateIs2D = is2D
        }
        // Comparison arrows are runtime-only renderer state; keep the delegate's
        // toggle in step with the sidebar on every delegate refresh.
        renderer?.showDisplacementArrows = state.showComparisonArrows
        installEditorBZCache()
    }

    func setNeedsRender() {
        renderRequestCount += 1
        renderer?.currentCamera = camera
        renderer2D?.currentCamera = camera
        refreshDelegate()
        // Displacement arrows follow the displayed atom ordering (a frame
        // reload may change indices); rebuild them on every render request.
        updateDisplacementArrows()
        updateLabels()
        let text = buildInfoText()
        if infoPanel.string != text { infoPanel.string = text }
        // Keep the sidebar Forces readout in sync with the scene's forceSet.
        if state.forceSummary != buildForceSummary() { state.forceSummary = buildForceSummary() }
        // Reflect viewport selection into the atom table (only when changed).
        syncAtomTableSelection()
        canvas.draw()
    }

    /// Guards the main syncFromState() path while reloadFrame assigns
    /// state.frameIndex (which would otherwise fire onChange and re-enter).
    var isReloadingFrame = false

    var isSyncingState = false

    /// Last-seen value of `state.routeGeneration`. A whole-route replacement bumps
    /// that counter; when it changes we clear any stale node selection. Single-node
    /// edits leave the counter untouched, so editing a selected node keeps its
    /// highlight. Initialized in init/syncFromState from the current state.
    var lastRouteGeneration = -1

    /// Last-computed region integration inputs, used to guard against redundant
    /// recomputation when the sidebar fires onChange for unrelated reasons.
    var lastRegionShape: RegionShape = .box

    var lastRegionCenter: SIMD3<Float> = .zero

    var lastRegionHalfExtents: SIMD3<Float> = SIMD3<Float>(2, 2, 2)

    var lastRegionRadius: Float = 2

    var hasComputedRegion = false

    /// Rebuild the band surface from the mesh + the sidebar's explicit band
    /// selection (an empty selection builds a sheets-less surface). Skips the
    /// work when the selection and mesh content are unchanged. Called from
    /// syncFromState and after frame reloads.
    var lastBandSurfaceBuildKey: (selection: Set<Int>, content: UInt64)? = nil
}

/// Drag-and-drop onto the viewer. The content view (an NSSplitView) is registered
/// for file drags in `layoutSplit()`; on drop it hands the file to the window's
/// delegate (the MainWindowController) to parse and load. Reads file URLs plus
/// string paths for compatibility with the legacy filenames pboard type.
///
/// NSDraggingDestination is already adopted by NSView; these are overrides of
/// its (optional) methods, not a retroactive conformance.
extension NSSplitView {
    /// Validate that the drag carries a single supported file URL before
    /// advertising a copy operation. Reads only file URLs (`urlReadingFileURLsOnly`)
    /// and applies the same supported-file rules the Open panel uses, so an
    /// unsupported file never advertises a drop and silently no-ops.
    private static func supportedFileURL(from info: NSDraggingInfo) -> URL? {
        let pb = info.draggingPasteboard
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let url = (pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL])?.first
            ?? (pb.readObjects(forClasses: [NSString.self], options: nil) as? [String]).flatMap { strings in
                strings.first.map { URL(fileURLWithPath: $0) }
            }
        guard let url else { return nil }
        return (App.supportsOpenURL(url) && !url.hasDirectoryPath) ? url : nil
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        return Self.supportedFileURL(from: sender) != nil ? .copy : []
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        return Self.supportedFileURL(from: sender) != nil ? .copy : []
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = Self.supportedFileURL(from: sender) else { return false }
        guard let controller = window?.delegate as? MainWindowController else { return false }
        controller.loadDroppedFile(url)
        return true
    }
}
