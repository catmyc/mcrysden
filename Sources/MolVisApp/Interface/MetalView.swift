import AppKit
import MetalKit
import simd

protocol World: AnyObject {
    var camera: Camera { get set }
    var scene: Scene { get set }
    var isReciprocalPathEditing: Bool { get }
    func setNeedsRender()
    /// The camera the scene is drawn with: the flat styles have no perspective.
    /// Picking must use it to match the pixels.
    func renderCamera() -> Camera
    /// Radius of what the camera was last fitted to. It sets how far the user can zoom.
    var framedRadius: Float { get }
    /// Shows the whole structure again, from the present direction.
    func fitStructure()
    /// Toggle selection of one atom index (measurement-cap aware).
    func toggleSelection(_ index: Int)
    /// Adjust slab plane A distance by `delta` (right-drag): applies the new
    /// slab so atoms are actually filtered, instead of mutating a bare field.
    func adjustSlabPlaneA(by delta: Float)
    /// Handle a click in reciprocal k-path edit mode. `click` is the pointer in
    /// top-origin pixel coordinates; `viewport` is the drawable size in pixels.
    /// Returns true if the click was consumed — when it was, the caller must skip
    /// atom hit-testing so selection never fires while editing the route.
    func handleReciprocalPathClick(at click: SIMD2<Float>, viewport: SIMD2<Float>) -> Bool
    /// Handle pointer movement in reciprocal k-path edit mode. `point` is nil when
    /// the pointer leaves the view or a gesture begins; otherwise it is a top-origin
    /// coordinate in the view's logical drawable space, matching the click hook.
    /// `viewport` is the corresponding finite, positive logical drawable size.
    func handleReciprocalPathHover(at point: SIMD2<Float>?, viewport: SIMD2<Float>)
    /// Called once for each actual valid logical viewport-size change. The default
    /// implementation below preserves ordinary redraw behavior for other worlds.
    func reciprocalViewportSizeDidChange(_ viewport: SIMD2<Float>)
    func reciprocalAccessibilityDescriptors(viewport: SIMD2<Float>) -> [ReciprocalAccessibilityDescriptor]
    func focusReciprocalAccessibilityCandidate(_ descriptor: ReciprocalAccessibilityDescriptor)
    func activateReciprocalAccessibilityCandidate(_ descriptor: ReciprocalAccessibilityDescriptor) -> Bool
    func clearReciprocalAccessibilityFocus()
}

extension World {
    var isReciprocalPathEditing: Bool { false }
    func reciprocalViewportSizeDidChange(_ viewport: SIMD2<Float>) { setNeedsRender() }
    func reciprocalAccessibilityDescriptors(viewport: SIMD2<Float>)
        -> [ReciprocalAccessibilityDescriptor] { [] }
    func focusReciprocalAccessibilityCandidate(_ descriptor: ReciprocalAccessibilityDescriptor) {}
    func activateReciprocalAccessibilityCandidate(_ descriptor: ReciprocalAccessibilityDescriptor) -> Bool { false }
    func clearReciprocalAccessibilityFocus() {}
}

enum ReciprocalKeyboardAction {
    case previous
    case next
    case activate
    case clear
}

struct ReciprocalAccessibilityDescriptor: Equatable {
    let candidate: BZCandidate
    let screenPoint: SIMD2<Float>
    let screenRadius: Float
    let label: String
    let value: String
    let help: String

    init(candidate: BZCandidate, screenPoint: SIMD2<Float>, screenRadius: Float = 8,
         label: String, value: String, help: String) {
        self.candidate = candidate
        self.screenPoint = screenPoint
        self.screenRadius = screenRadius
        self.label = label
        self.value = value
        self.help = help
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.candidate.point == rhs.candidate.point
            && lhs.candidate.cartesian == rhs.candidate.cartesian
            && lhs.candidate.type.rawValue == rhs.candidate.type.rawValue
            && lhs.screenPoint == rhs.screenPoint
            && lhs.screenRadius == rhs.screenRadius
            && lhs.label == rhs.label
            && lhs.value == rhs.value
            && lhs.help == rhs.help
    }
}

final class ReciprocalAccessibilityElement: NSAccessibilityElement {
    let descriptor: ReciprocalAccessibilityDescriptor
    weak var owner: MetalView?

    init(descriptor: ReciprocalAccessibilityDescriptor, owner: MetalView) {
        self.descriptor = descriptor
        self.owner = owner
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityLabel(descriptor.label)
        setAccessibilityValue(descriptor.value)
        setAccessibilityHelp(descriptor.help)
        setAccessibilityEnabled(true)
    }

    override func accessibilityParent() -> Any? { owner }

    override func accessibilityFrame() -> NSRect {
        guard let owner else { return .zero }
        return owner.accessibilityFrame(for: descriptor.screenPoint,
                                        radius: descriptor.screenRadius,
                                        viewport: owner.bounds.size)
    }

    override func accessibilityPerformPress() -> Bool {
        owner?.activateReciprocalAccessibilityElement(self) ?? false
    }
}

final class MetalView: MTKView {
    weak var world: World?
    private var lastMouse: NSPoint?
    /// Where the button went down, if that can become a click.
    private var mouseDownPos: NSPoint?
    /// The number of a mouse-down that also brings the window to the front.
    private var activatingClick: Int?
    /// For the second click of a double click, which takes back what the first one did.
    private var selectionBeforeClick: (atoms: [Int], result: MeasurementResult?)?
    private var reciprocalHoverTrackingArea: NSTrackingArea?
    private var lastReciprocalHoverViewport: SIMD2<Float>?
    private var lastLogicalBoundsSize: CGSize?
    private var reciprocalAccessibilityElements: [ReciprocalAccessibilityElement] = []
    private var reciprocalAccessibilityDescriptors: [ReciprocalAccessibilityDescriptor] = []
    private var reciprocalKeyboardFocusIndex: Int?
    private var reciprocalAccessibilityWasQueried = false

    /// Tests replace this with a recorder; production keeps AppKit's global
    /// notification mechanism as the default.
    var accessibilityNotificationPoster: (NSAccessibility.Notification, Any) -> Void = {
        notification, element in
        NSAccessibility.post(element: element, notification: notification)
    }

    /// A click takes the focus away from the text fields of the sidebar. The arrow keys then
    /// turn the structure or, in the k-path editor, go from landmark to landmark.
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect, device: MTLDevice?) {
        super.init(frame: frame, device: device)
        commonInit()
    }
    required init(coder: NSCoder) { super.init(coder: coder); commonInit() }

    private func commonInit() {
        colorPixelFormat = .rgba8Unorm
        depthStencilPixelFormat = .depth32Float
        preferredFramesPerSecond = 60
        // On-demand rendering: we call setNeedsDisplay() ourselves after each
        // camera/scene change instead of driving a continuous display loop.
        enableSetNeedsDisplay = true
        isPaused = true
        if bounds.size.width.isFinite, bounds.size.height.isFinite,
           bounds.size.width > 0, bounds.size.height > 0 {
            lastLogicalBoundsSize = bounds.size
        }
        // delegate is the Renderer, set by owner after init
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        notifyWorldOfLogicalSizeChange()
    }

    override func setBoundsSize(_ newSize: NSSize) {
        super.setBoundsSize(newSize)
        notifyWorldOfLogicalSizeChange()
    }

    /// Resize the persistent overlay through the normal World render path, but
    /// only once for each valid logical drawable size. This also catches split
    /// divider changes, which do not require an NSWindow resize notification.
    private func notifyWorldOfLogicalSizeChange() {
        let size = bounds.size
        guard size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else {
            guard lastLogicalBoundsSize != nil else { return }
            lastLogicalBoundsSize = nil
            clearReciprocalFocusForResize()
            return
        }
        guard lastLogicalBoundsSize != size else { return }
        lastLogicalBoundsSize = size
        clearReciprocalFocusForResize()
        world?.reciprocalViewportSizeDidChange(SIMD2<Float>(Float(size.width), Float(size.height)))
    }

    private func clearReciprocalFocusForResize() {
        invalidateReciprocalAccessibilityFocus()
        world?.clearReciprocalAccessibilityFocus()
    }

    /// Converts AppKit's bottom-origin view point to the top-origin coordinates
    /// consumed by reciprocal-space picking. The returned viewport intentionally
    /// uses the same logical bounds as `mouseUp`, rather than a backing-scale
    /// conversion, so hover and click projections remain identical.
    static func reciprocalHoverPayload(for point: NSPoint, bounds: NSRect)
        -> (point: SIMD2<Float>, viewport: SIMD2<Float>)? {
        guard let viewport = reciprocalHoverViewport(for: bounds),
              point.x.isFinite, point.y.isFinite else { return nil }
        let x = Float(point.x)
        let y = Float(bounds.height) - Float(point.y)
        guard x.isFinite, y.isFinite,
              x >= 0, x <= viewport.x, y >= 0, y <= viewport.y else { return nil }
        return (SIMD2<Float>(x, y), viewport)
    }

    /// Returns a finite, positive viewport or nil for a zero/invalid view.
    static func reciprocalHoverViewport(for bounds: NSRect) -> SIMD2<Float>? {
        guard bounds.origin.x.isFinite, bounds.origin.y.isFinite,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0 else { return nil }
        let viewport = SIMD2<Float>(Float(bounds.width), Float(bounds.height))
        guard viewport.x.isFinite, viewport.y.isFinite else { return nil }
        return viewport
    }

    override func updateTrackingAreas() {
        if let area = reciprocalHoverTrackingArea {
            removeTrackingArea(area)
            reciprocalHoverTrackingArea = nil
        }
        super.updateTrackingAreas()

        // `.inVisibleRect` makes AppKit keep this area aligned with clipping and
        // resizing; no continuous MTKView rendering loop is needed for tracking.
        // Do not clear hover or accessibility state here: AppKit can rebuild
        // tracking areas without changing geometry, and the hover callback also
        // owns the keyboard tooltip state. Mouse exit, gestures, and explicit
        // geometry invalidation handle genuine pointer/presentation changes.
        guard Self.reciprocalHoverViewport(for: bounds) != nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        reciprocalHoverTrackingArea = area
    }

    private func sendReciprocalPathHover(for event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let payload = Self.reciprocalHoverPayload(for: point, bounds: bounds) else { return }
        clearReciprocalAccessibilityFocusForPointer()
        lastReciprocalHoverViewport = payload.viewport
        world?.handleReciprocalPathHover(at: payload.point, viewport: payload.viewport)
    }

    private var hasReciprocalAccessibilityFocus: Bool {
        reciprocalKeyboardFocusIndex != nil
            || reciprocalAccessibilityElements.contains(where: { $0.isAccessibilityFocused() })
    }

    /// Pointer hover owns the shared reciprocal tooltip. Clear every local AX
    /// representation before the world receives the pointer candidate, so the
    /// controller cannot leave a keyboard-focused child behind the pointer UI.
    private func clearReciprocalAccessibilityFocusForPointer() {
        guard hasReciprocalAccessibilityFocus else { return }
        reciprocalKeyboardFocusIndex = nil
        clearAccessibilityElementFocus()
        world?.clearReciprocalAccessibilityFocus()
        postReciprocalAccessibilityNotification(.focusedUIElementChanged)
    }

    private func clearReciprocalPathHover() {
        // If the view was resized to zero before the exit event arrived, retain
        // the last valid viewport so the clear notification still has valid data.
        guard let viewport = Self.reciprocalHoverViewport(for: bounds) ?? lastReciprocalHoverViewport else {
            return
        }
        lastReciprocalHoverViewport = nil
        world?.handleReciprocalPathHover(at: nil, viewport: viewport)
    }

    override func mouseEntered(with e: NSEvent) {
        super.mouseEntered(with: e)
        sendReciprocalPathHover(for: e)
    }

    override func mouseMoved(with e: NSEvent) {
        super.mouseMoved(with: e)
        sendReciprocalPathHover(for: e)
    }

    override func mouseExited(with e: NSEvent) {
        clearReciprocalPathHover()
        super.mouseExited(with: e)
    }

    // MARK: - Mouse

    /// A drag also works in a window that is not in front. A click there only brings it to the front.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        activatingClick = event?.eventNumber
        return true
    }

    override func mouseDown(with event: NSEvent) {
        clearReciprocalPathHover()
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        lastMouse = point
        let activates = event.eventNumber == activatingClick
        activatingClick = nil
        mouseDownPos = activates ? nil : point
        if activates { selectionBeforeClick = nil }
    }

    override func mouseDragged(with event: NSEvent) {
        let movesStructure = !event.modifierFlags.isDisjoint(with: [.option, .shift])
        drag(to: event, moving: movesStructure)
    }

    override func mouseUp(with event: NSEvent) {
        lastMouse = nil
        guard let down = mouseDownPos else { return }
        mouseDownPos = nil
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - down.x, point.y - down.y) < 5 else { return }   // a drag, not a click
        click(at: point, count: event.clickCount)
    }

    override func rightMouseDown(with event: NSEvent) {
        clearReciprocalPathHover()
        lastMouse = convert(event.locationInWindow, from: nil)
    }

    /// Moves the plane of a slab if there is one, or else the structure.
    override func rightMouseDragged(with event: NSEvent) {
        guard world?.scene.slab != nil, let last = lastMouse else { return drag(to: event, moving: true) }
        let point = convert(event.locationInWindow, from: nil)
        lastMouse = point
        world?.adjustSlabPlaneA(by: Float(point.y - last.y) * 0.05)
    }

    override func rightMouseUp(with event: NSEvent) {
        lastMouse = nil
    }

    /// Turns or moves the structure with the pointer. Turning does not depend on the zoom: a drag
    /// across the shorter side of the view is half a turn. A moved structure stays under the pointer.
    private func drag(to event: NSEvent, moving: Bool) {
        let point = convert(event.locationInWindow, from: nil)
        defer { lastMouse = point }
        guard let last = lastMouse, let world else { return }
        let step = SIMD2<Float>(Float(point.x - last.x), Float(point.y - last.y))
        guard step != .zero else { return }
        if moving {
            world.camera.move(by: step * world.renderCamera().unitsPerPoint(in: bounds.size))
        } else {
            let angle = step * (.pi / shorterSide)
            world.camera.turn(right: angle.x, up: angle.y)
        }
        world.setNeedsRender()
    }

    private var shorterSide: Float { max(1, Float(min(bounds.width, bounds.height))) }

    // MARK: - Clicks

    /// A click selects an atom. A double click brings the atom under the pointer, or else the whole
    /// structure, into the middle of the view.
    func click(at point: NSPoint, count: Int) {
        guard bounds.width > 1, bounds.height > 1, let world else { return }
        // The editor of the k-path works without a structure and takes every click.
        let place = SIMD2<Float>(Float(point.x), Float(bounds.height - point.y))
        let viewport = SIMD2<Float>(Float(bounds.width), Float(bounds.height))
        guard !world.handleReciprocalPathClick(at: place, viewport: viewport) else { return }
        let atom = self.atom(at: point)
        guard count == 2 else {
            selectionBeforeClick = (world.scene.selectedAtoms, world.scene.measurementResult)
            if let atom { world.toggleSelection(atom.atom) }
            return
        }
        // The first click of the two has changed the selection.
        if let before = selectionBeforeClick {
            world.scene.selectedAtoms = before.atoms
            world.scene.measurementResult = before.result
        }
        bringToMiddle(atom)
    }

    private func bringToMiddle(_ atom: DisplayedAtom?) {
        clearReciprocalPathHover()
        guard let world else { return }
        guard let atom else { return world.fitStructure() }
        world.camera.center = atom.position
        world.setNeedsRender()
    }

    /// The atom that is seen at this place, which can be the copy of an atom on the border of the
    /// cell. Small atoms can be hit within 6 points. Hidden atoms cannot be picked.
    func atom(at point: NSPoint) -> DisplayedAtom? {
        guard let world, MetalView.hitTestEnabled(scene: world.scene) else { return nil }
        let scene = world.scene
        let camera = world.renderCamera()
        let view = camera.viewMatrix()
        let size = SIMD2<Float>(Float(bounds.width), Float(bounds.height))
        let projection = camera.projectionMatrix(aspect: size.x / size.y)
        let target = SIMD2<Float>(Float(point.x), Float(point.y))
        var nearest: (atom: DisplayedAtom, depth: Float)?
        for atom in scene.displayedAtoms() {
            let seen = view * SIMD4<Float>(atom.position, 1)
            let clip = projection * seen
            let depth = -seen.z
            guard depth > 0.01, clip.w > 1e-6, depth < nearest?.depth ?? .infinity else { continue }
            let place = SIMD2<Float>(clip.x, clip.y) / clip.w
            let pixels = (place * 0.5 + 0.5) * size
            let radius = scene.drawnRadius(of: scene.atoms[atom.atom].atomicNumber)
            let reach = radius * projection.columns.1.y / clip.w * size.y / 2
            if simd_distance(pixels, target) <= max(reach, 6) { nearest = (atom, depth) }
        }
        return nearest?.atom
    }

    /// Whether atom picking is enabled for this scene: requires atoms present
    /// AND the structure not hidden. Hidden structures must not be clickable,
    /// and there is nothing to pick in an empty scene.
    static func hitTestEnabled(scene: Scene) -> Bool {
        scene.atoms.count > 0 && scene.showStructure
    }

    // MARK: - Zoom and roll

    /// Enlarges the picture `factor` times around a point of the view, or around its middle.
    func zoom(by factor: Float, at point: NSPoint? = nil) {
        guard let world, factor.isFinite, factor > 0, factor != 1 else { return }
        clearReciprocalPathHover()
        var place = SIMD2<Float>.zero
        if let point {
            let fromMiddle = SIMD2<Float>(Float(point.x - bounds.midX), Float(point.y - bounds.midY))
            place = fromMiddle * world.renderCamera().unitsPerPoint(in: bounds.size)
        }
        world.camera.zoom(by: factor, at: place, within: world.camera.zoomLimits(radius: world.framedRadius))
        world.setNeedsRender()
    }

    /// Zooms to the pointer: in when the fingers or the wheel move away from the user, whatever
    /// the system setting for the scroll direction. The rest of a flick is ignored, so that the
    /// picture stands still as soon as the fingers leave the trackpad.
    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        let away = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        let factor = MetalView.zoomFactor(scrolling: Float(away), isPrecise: event.hasPreciseScrollingDeltas)
        zoom(by: factor, at: convert(event.locationInWindow, from: nil))
    }

    /// A trackpad reports points and a wheel reports steps. One step enlarges by 7.5 %, as in
    /// XCrySDen; fast turning is limited, because macOS speeds it up a lot.
    static func zoomFactor(scrolling delta: Float, isPrecise: Bool) -> Float {
        guard delta.isFinite else { return 1 }
        let steps = isPrecise ? delta / 15 : min(max(delta, -5), 5)
        return pow(1.075, min(max(steps, -20), 20))
    }

    /// The structure keeps its place between the fingers.
    override func magnify(with event: NSEvent) {
        zoom(by: MetalView.zoomFactor(pinching: Float(event.magnification)),
             at: convert(event.locationInWindow, from: nil))
    }

    static func zoomFactor(pinching magnification: Float) -> Float {
        guard magnification.isFinite else { return 1 }
        return min(max(1 + magnification, 0.5), 2)
    }

    /// A double tap with two fingers does the same as a double click.
    override func smartMagnify(with event: NSEvent) {
        guard world?.isReciprocalPathEditing == false else { return }
        bringToMiddle(atom(at: convert(event.locationInWindow, from: nil)))
    }

    override func rotate(with event: NSEvent) {
        guard let world, event.rotation.isFinite else { return }
        clearReciprocalPathHover()
        world.camera.roll(by: event.rotation * .pi / 180)
        world.setNeedsRender()
    }

    // MARK: - Keys

    /// Arrow keys turn the structure, with Option they move it, and with Shift they turn the
    /// picture. Plus and minus zoom. Returns false for every other key.
    func navigate(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard !isHidden, modifiers.isDisjoint(with: [.command, .control]) else { return false }
        switch event.characters {
        case "+", "=": zoom(by: 1.25)
        case "-": zoom(by: 0.8)
        default:
            guard let world, let direction = MetalView.direction(of: event.specialKey) else { return false }
            clearReciprocalPathHover()
            if modifiers == .option {
                world.camera.move(by: direction * world.renderCamera().halfShorterSide / 10)
            } else if modifiers == .shift {
                world.camera.roll(by: -direction.x * .pi / 36)
            } else {
                world.camera.turn(right: direction.x * .pi / 36, up: direction.y * .pi / 36)
            }
            world.setNeedsRender()
        }
        return true
    }

    private static func direction(of key: NSEvent.SpecialKey?) -> SIMD2<Float>? {
        switch key {
        case .leftArrow: return SIMD2<Float>(-1, 0)
        case .rightArrow: return SIMD2<Float>(1, 0)
        case .upArrow: return SIMD2<Float>(0, 1)
        case .downArrow: return SIMD2<Float>(0, -1)
        default: return nil
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let action = Self.reciprocalKeyboardAction(for: event),
              handleReciprocalKeyboard(action) else {
            super.keyDown(with: event)
            return
        }
    }

    /// Translate only unmodified editor keys. Ordinary command/control/option
    /// shortcuts continue through AppKit, as do all keys outside edit mode.
    static func reciprocalKeyboardAction(for event: NSEvent) -> ReciprocalKeyboardAction? {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isEmpty else { return nil }
        switch event.keyCode {
        case 123, 126: return .previous
        case 124, 125: return .next
        case 36, 76, 49: return .activate
        case 53: return .clear
        default: return nil
        }
    }

    /// Direct seam for tests and the event handler. Arrow order follows the
    /// deterministic BZ candidate order; left/up move backward and right/down
    /// move forward through that same order.
    @discardableResult
    func handleReciprocalKeyboard(_ action: ReciprocalKeyboardAction) -> Bool {
        guard let world, world.isReciprocalPathEditing else { return false }
        guard let viewport = Self.reciprocalHoverViewport(for: bounds) else {
            invalidateReciprocalAccessibilityFocus()
            world.clearReciprocalAccessibilityFocus()
            return false
        }

        switch action {
        case .clear:
            let hadFocus = hasReciprocalAccessibilityFocus
            reciprocalKeyboardFocusIndex = nil
            clearAccessibilityElementFocus()
            world.clearReciprocalAccessibilityFocus()
            if hadFocus {
                postReciprocalAccessibilityNotification(.focusedUIElementChanged)
            }
            return true
        case .activate:
            let descriptors = currentReciprocalAccessibilityDescriptors(viewport: viewport)
            guard let index = reciprocalKeyboardFocusIndex,
                  descriptors.indices.contains(index) else { return false }
            return world.activateReciprocalAccessibilityCandidate(descriptors[index])
        case .previous, .next:
            let descriptors = currentReciprocalAccessibilityDescriptors(viewport: viewport)
            guard !descriptors.isEmpty else { return false }
            let previousFocus = reciprocalKeyboardFocusIndex
            let delta = action == .previous ? -1 : 1
            let nextIndex: Int
            if let current = reciprocalKeyboardFocusIndex, descriptors.indices.contains(current) {
                nextIndex = (current + delta + descriptors.count) % descriptors.count
            } else {
                nextIndex = delta < 0 ? descriptors.count - 1 : 0
            }
            reciprocalKeyboardFocusIndex = nextIndex
            clearAccessibilityElementFocus()
            world.focusReciprocalAccessibilityCandidate(descriptors[nextIndex])
            _ = accessibilityElementsForReciprocalLandmarks()
            if let element = reciprocalAccessibilityElements[safe: nextIndex] {
                element.setAccessibilityFocused(true)
            }
            if previousFocus != nextIndex {
                if let element = reciprocalAccessibilityElements[safe: nextIndex] {
                    postReciprocalAccessibilityNotification(.focusedUIElementChanged,
                                                             element: element)
                }
            }
            return true
        }
    }

    /// Return the current AX children directly for tests and embedding paths
    /// where VoiceOver is unavailable. The normal AppKit path uses the same
    /// collection through `accessibilityChildren()`.
    func reciprocalAccessibilityElementsForTesting() -> [NSAccessibilityElement] {
        accessibilityElementsForReciprocalLandmarks()
    }

    /// Current keyboard focus is intentionally exposed only as an index into
    /// the current visible descriptor list; it is never persisted in Scene.
    var reciprocalKeyboardFocusIndexForTesting: Int? { reciprocalKeyboardFocusIndex }

    override func accessibilityChildren() -> [Any]? {
        let base = super.accessibilityChildren() ?? []
        let reciprocal = accessibilityElementsForReciprocalLandmarks()
        return base + reciprocal
    }

    private func currentReciprocalAccessibilityDescriptors(viewport: SIMD2<Float>)
        -> [ReciprocalAccessibilityDescriptor] {
        guard world?.isReciprocalPathEditing == true else {
            invalidateReciprocalAccessibilityFocus()
            return []
        }
        return world?.reciprocalAccessibilityDescriptors(viewport: viewport) ?? []
    }

    private func accessibilityElementsForReciprocalLandmarks() -> [ReciprocalAccessibilityElement] {
        guard let viewport = Self.reciprocalHoverViewport(for: bounds),
              world?.isReciprocalPathEditing == true else {
            invalidateReciprocalAccessibilityFocus()
            return []
        }
        let wasQueried = reciprocalAccessibilityWasQueried
        reciprocalAccessibilityWasQueried = true
        let descriptors = currentReciprocalAccessibilityDescriptors(viewport: viewport)
        guard descriptors != reciprocalAccessibilityDescriptors else {
            return reciprocalAccessibilityElements
        }
        let hadExistingAccessibilityState = !reciprocalAccessibilityDescriptors.isEmpty
            || !reciprocalAccessibilityElements.isEmpty
        clearAccessibilityElementFocus()
        reciprocalAccessibilityDescriptors = descriptors
        reciprocalAccessibilityElements = descriptors.map {
            ReciprocalAccessibilityElement(descriptor: $0, owner: self)
        }
        if let index = reciprocalKeyboardFocusIndex,
           reciprocalAccessibilityElements.indices.contains(index) {
            reciprocalAccessibilityElements[index].setAccessibilityFocused(true)
        } else if !reciprocalAccessibilityElements.indices.contains(reciprocalKeyboardFocusIndex ?? -1) {
            reciprocalKeyboardFocusIndex = nil
        }
        if hadExistingAccessibilityState || wasQueried {
            postReciprocalAccessibilityNotification(.layoutChanged)
        }
        return reciprocalAccessibilityElements
    }

    func invalidateReciprocalAccessibilityFocus() {
        let hadAccessibilityState = reciprocalAccessibilityWasQueried
            || !reciprocalAccessibilityDescriptors.isEmpty
            || !reciprocalAccessibilityElements.isEmpty
        let hadFocus = hasReciprocalAccessibilityFocus
        reciprocalKeyboardFocusIndex = nil
        clearAccessibilityElementFocus()
        reciprocalAccessibilityDescriptors = []
        reciprocalAccessibilityElements = []
        reciprocalAccessibilityWasQueried = false
        if hadAccessibilityState {
            postReciprocalAccessibilityNotification(.layoutChanged)
        }
        if hadFocus {
            postReciprocalAccessibilityNotification(.focusedUIElementChanged)
        }
    }

    private func clearAccessibilityElementFocus() {
        for element in reciprocalAccessibilityElements {
            element.setAccessibilityFocused(false)
        }
    }

    fileprivate func activateReciprocalAccessibilityElement(_ element: ReciprocalAccessibilityElement) -> Bool {
        guard let viewport = Self.reciprocalHoverViewport(for: bounds),
              let current = currentReciprocalAccessibilityDescriptors(viewport: viewport)
                .first(where: { $0 == element.descriptor }) else { return false }
        return world?.activateReciprocalAccessibilityCandidate(current) ?? false
    }

    private func postReciprocalAccessibilityNotification(
        _ notification: NSAccessibility.Notification,
        element: Any? = nil
    ) {
        accessibilityNotificationPoster(notification, element ?? self)
    }

    func accessibilityFrame(for point: SIMD2<Float>, radius: Float, viewport: CGSize) -> NSRect {
        guard point.x.isFinite, point.y.isFinite,
              radius.isFinite, radius > 0,
              let window else { return .zero }
        guard let logicalViewport = Self.reciprocalHoverViewport(
            for: NSRect(origin: .zero, size: viewport)) else { return .zero }
        let localY = CGFloat(logicalViewport.y) - CGFloat(point.y)
        let diameter = CGFloat(radius) * 2
        let local = NSRect(x: CGFloat(point.x) - CGFloat(radius), y: localY - CGFloat(radius),
                           width: diameter, height: diameter)
        let inWindow = convert(local, to: nil)
        return window.convertToScreen(inWindow)
    }

    /// Compatibility seam for callers that do not have a projected landmark
    /// descriptor. Real reciprocal elements always use the dynamic overload.
    func accessibilityFrame(for point: SIMD2<Float>, viewport: CGSize) -> NSRect {
        accessibilityFrame(for: point, radius: 8, viewport: viewport)
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
