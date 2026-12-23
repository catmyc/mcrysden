import AppKit

/// What a viewer window needs from the app around it.
protocol ViewerOwner: AnyObject {
    func viewerDidClose(_ viewer: MainWindowController)
    func viewer(_ viewer: MainWindowController, didOpen url: URL)
    func viewer(_ viewer: MainWindowController, couldNotOpen url: URL)
    /// Opens each file in a window of its own.
    func openInOtherWindows(_ urls: [URL], as format: ParseFormat?)
}

/// Opening files. They are read in the background: the window keeps what it shows until the new
/// file is ready, and for good if that cannot be read.
extension MainWindowController {
    /// Opens the first file in this window and the others in new ones.
    func open(_ urls: [URL], as format: ParseFormat? = nil) {
        guard let first = urls.first else { return }
        open(first, as: format)
        owner?.openInOtherWindows(Array(urls.dropFirst()), as: format)
    }

    func open(_ url: URL, as format: ParseFormat? = nil) {
        // A view script changes how the open structure is shown. It is not a document itself.
        if url.pathExtension.lowercased() == "tcl" { return loadXcrydenScript(url) }
        load(url) { try App.readDocument(url, as: format) }
    }

    /// Shows the file again as it is on disk.
    func revertToSource() {
        guard let url = documentURL else { return }
        let format = forcedFormat
        load(url) { try App.readDocument(url, as: format) }
    }

    /// Reads the structure again after another program has changed its file. The view, the
    /// settings and the frame stay, so that a running calculation can be followed.
    func reloadChangedFile() {
        guard let source = sourceURL, let documentURL else { return }
        let (shown, format, camera, bookmarks) = (scene, forcedFormat, camera, cameraBookmarks)
        let (sampling, frameCount) = (state.kPathSampling, state.frameCount)
        load(documentURL) {
            var document = try App.readAgain(source, as: format, keeping: shown, frameCount: frameCount)
            document.savedURL = documentURL
            document.camera = camera
            document.cameraBookmarks = bookmarks
            document.kPathSampling = sampling
            return document
        }
    }

    /// Runs `read` in the background and shows its result, unless another file was opened in this
    /// window or the window was closed in the meantime.
    private func load(_ url: URL, _ read: @escaping () throws -> LoadedDocument) {
        loadGeneration += 1
        let generation = loadGeneration
        state.isPlaying = false
        shell.model.openingFile = url.lastPathComponent
        refreshShell()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result(catching: read)
            DispatchQueue.main.async {
                guard let self, self.loadGeneration == generation else { return }
                self.finishLoading(url, result)
            }
        }
    }

    private func finishLoading(_ url: URL, _ result: Result<LoadedDocument, Error>) {
        shell.model.openingFile = nil
        switch result {
        case .success(let document):
            // The plots asked for on the command line belong to the file named there.
            if url != documentURL { electronicStructureFlags = ElectronicStructureFlags() }
            show(document)
            owner?.viewer(self, didOpen: url)
        case .failure(let error):
            refreshShell()
            presentError(error, title: "\(url.lastPathComponent) could not be opened")
            owner?.viewer(self, couldNotOpen: url)
        }
    }
}

/// Opens files that are dropped anywhere on the window. AppKit passes the drag to the delegate.
extension MainWindowController: NSDraggingDestination {
    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let files = Self.files(in: sender)
        guard let first = files.first, window.attachedSheet == nil else { return [] }
        shell.stage.dropTitle = files.count == 1 ? "Open \(first.lastPathComponent)" : "Open \(files.count) files"
        return .copy
    }

    func draggingExited(_ sender: NSDraggingInfo?) { shell.stage.dropTitle = nil }

    func draggingEnded(_ sender: NSDraggingInfo) { shell.stage.dropTitle = nil }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let files = Self.files(in: sender)
        open(files)
        return !files.isEmpty
    }

    private static func files(in drag: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = drag.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]
        return (urls ?? []).filter(App.canOpen)
    }
}
