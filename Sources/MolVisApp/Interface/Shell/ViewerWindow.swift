import AppKit

/// The window of a viewer. It remembers where the last one was.
final class ViewerWindow: NSWindow {
    private static let frameName = "Viewer"

    /// Gets the keys that no view in the window has used, and tells whether it used one.
    var onKey: ((NSEvent) -> Bool)?

    /// A click in this view ends typing in the sidebar, so that the next keys reach `onKey`. The
    /// view itself does not take the keyboard focus, and then AppKit leaves it where it is.
    weak var stage: NSView?

    /// The edits of the structure, to undo them. Every edit registers a group of its own. AppKit
    /// would ask the delegate for this only once, before there is one.
    private let edits: UndoManager = {
        let edits = UndoManager()
        edits.levelsOfUndo = 64
        edits.groupsByEvent = false
        return edits
    }()

    override var undoManager: UndoManager? { edits }

    init(content: NSViewController) {
        let size = NSSize(width: 1200, height: 780)
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        // The controller owns the window, so closing must not release it a second time.
        isReleasedWhenClosed = false
        toolbarStyle = .unified
        contentMinSize = NSSize(width: 720, height: 460)
        // Assigning the content shrinks the window to the size of its view.
        contentViewController = content
        setContentSize(size)
    }

    /// Puts the window where the last one was, or a step away from `neighbour` with the same size.
    func place(near neighbour: NSWindow?) {
        if !setFrameUsingName(Self.frameName) { center() }
        guard let neighbour, !neighbour.styleMask.contains(.fullScreen) else { return }
        setFrame(NSRect(origin: frame.origin, size: neighbour.frame.size), display: false)
        cascadeTopLeft(from: neighbour.cascadeTopLeft(from: .zero))
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, firstResponder is NSText, let stage,
           stage.bounds.contains(stage.convert(event.locationInWindow, from: nil)) {
            makeFirstResponder(nil)
        }
        super.sendEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    func rememberFrame() {
        guard isVisible, !styleMask.contains(.fullScreen) else { return }
        saveFrame(usingName: Self.frameName)
    }
}
