import AppKit

/// Makes viewer windows and serves their requests. The windows call this on the main thread.
extension App: ViewerOwner {
    /// Opens an empty viewer window, a step away from the active one.
    @MainActor
    @discardableResult
    func makeViewerWindow() -> MainWindowController {
        let neighbour = windowRegistry.active?.window
        let viewer = MainWindowController(scene: Scene(), showWindow: false)
        viewer.owner = self
        windowRegistry.add(viewer)
        viewer.present(near: neighbour)
        return viewer
    }

    func viewerDidClose(_ viewer: MainWindowController) {
        // Release the controller only after AppKit is done closing its window.
        DispatchQueue.main.async { [weak self] in self?.windowRegistry.remove(viewer) }
    }

    func viewer(_ viewer: MainWindowController, didOpen url: URL) { RecentFiles.note(url) }

    func viewer(_ viewer: MainWindowController, couldNotOpen url: URL) {
        if RecentFiles.last == url { RecentFiles.forgetLast() }
    }

    func openInOtherWindows(_ urls: [URL], as format: ParseFormat?) {
        MainActor.assumeIsolated {
            for url in urls { (emptyViewer ?? makeViewerWindow()).open(url, as: format) }
        }
    }

    /// A window without a document, used before another one is opened next to it.
    private var emptyViewer: MainWindowController? {
        windowRegistry.controllers.first { !$0.hasDocument && $0.shell.model.openingFile == nil }
    }
}
