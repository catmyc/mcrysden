import AppKit

/// Redraws the window at most once for each refresh of the display.
///
/// Drawing waits until the display takes the picture. If every request were drawn, one action that
/// asks for several redraws would block the main thread for several refreshes.
final class RedrawScheduler: NSObject {
    private var link: CADisplayLink?
    private var redraw: (() -> Void)?

    /// True while the app is not woken up for the next refresh.
    var isIdle: Bool { link?.isPaused ?? true }

    /// Runs `redraw` at the next refresh of the display that shows `window`. Requests that arrive
    /// before that are answered by the same redraw.
    func request(in window: NSWindow, redraw: @escaping () -> Void) {
        self.redraw = redraw
        if link == nil {
            link = window.displayLink(target: self, selector: #selector(displayDidRefresh))
            // The common modes include dragging a slider and an open menu.
            link?.add(to: .main, forMode: .common)
        }
        link?.isPaused = false
    }

    /// Drops a pending redraw and releases the display link, which would keep this object alive.
    func cancel() {
        redraw = nil
        link?.invalidate()
        link = nil
    }

    /// Called by the display link. For tests, too.
    @objc func displayDidRefresh() {
        guard let redraw else {
            // Nobody asked since the last refresh, so stop waking up the app.
            link?.isPaused = true
            return
        }
        self.redraw = nil
        redraw()
    }
}
