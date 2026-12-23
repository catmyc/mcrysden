import AppKit
import SwiftUI
import UniformTypeIdentifiers
import simd

/// Open, save, export and copy actions.
extension App {
    /// File > Save State As...
    @MainActor
    @objc func saveStateAs(_ sender: Any?) {
        guard let wc = mainWC else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "state.mvis-state"
        panel.allowedContentTypes = [Self.stateContentType]
        panel.beginSheetModal(for: wc.window) { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                try Self.validateGUIWriteDestination(url, source: wc.currentSourceURL)
                try wc.saveState(to: url)
            } catch {
                print("[mcrysden] save state failed: \(error)")
                self.presentFileOperationError(error, title: "save state failed", for: wc)
            }
        }
    }

    /// File > Export...  Present a save panel, then render the live scene/camera
    /// to the chosen URL at a viewport-derived size. Mirrors the Open workflow:
    /// main-thread scene/camera handoff, size validation inside exportScene, and a
    /// non-fatal console error on failure.
    @MainActor
    @objc func exportDocument(_ sender: Any?) {
        guard let wc = mainWC else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "export.png"
        panel.allowedContentTypes = Self.exportContentTypes
        panel.beginSheetModal(for: wc.window) { result in
            guard result == .OK, let url = panel.url else { return }
            let size = CGSize(width: self.exportOptions.width, height: self.exportOptions.height)
            do {
                try self.exportOptions.validate()
                _ = try Self.validatedExportSize(size)
                try Self.validateGUIWriteDestination(url, source: wc.currentSourceURL)
                try wc.exportCurrentView(to: url, size: size, options: self.exportOptions)
            } catch {
                print("[mcrysden] export failed: \(error)")
                self.presentFileOperationError(error, title: "export failed", for: wc)
            }
        }
    }

    /// File > Export Structure…  Choose a format from an accessory popup, then
    /// write the structure through the controller's direct-write path.
    @MainActor
    @objc func exportStructureDocument(_ sender: Any?) {
        guard let wc = mainWC else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "structure.xsf"
        panel.canCreateDirectories = true

        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 180, height: 25), pullsDown: false)
        for format in StructureExportFormat.allCases {
            popup.addItem(withTitle: format.label)
            popup.lastItem?.representedObject = format
            if format == .xsf { popup.select(popup.lastItem) }
        }
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 36))
        let label = NSTextField(labelWithString: "Format:")
        label.frame = NSRect(x: 0, y: 12, width: 50, height: 20)
        popup.frame = NSRect(x: 56, y: 10, width: 190, height: 25)
        accessory.addSubview(label)
        accessory.addSubview(popup)
        panel.accessoryView = accessory

        panel.beginSheetModal(for: wc.window) { result in
            guard result == .OK, let url = panel.url else { return }
            let format = popup.selectedItem?.representedObject as? StructureExportFormat ?? .xsf
            wc.exportStructure(format, to: url)
        }
    }

    @MainActor
    func presentFileOperationError(_ error: Error, title: String, for controller: MainWindowController) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: controller.window)
    }

    /// File > Open...
    @MainActor
    @objc func openDocument(_ sender: Any?) {
        guard let wc = mainWC else { return }
        let panel = NSOpenPanel()
        // Use a broad UTI and let ParseFormat perform the authoritative filename
        // filtering. QE projected-DOS suffixes encode atom/wfc metadata and cannot
        // be represented by a finite allowedContentTypes list.
        panel.allowedContentTypes = [.data]
        panel.delegate = self
        panel.beginSheetModal(for: wc.window) { result in
            guard result == .OK, let url = panel.url else { return }
            self.openFile(url, into: wc)
        }
    }

    /// Shared Open path used by Open..., Open Recent, Finder open events, and
    /// drag-and-drop: parse `url` and load it into `wc`. A parse failure is now
    /// surfaced in an alert on the target window as well as logged: the Finder
    /// path has no console for the user to read, and a window that silently did
    /// not change is indistinguishable from a hang.
    @MainActor
    @discardableResult
    func openFile(_ url: URL, into wc: MainWindowController? = nil) -> Bool {
        let wc = wc ?? mainWC
        guard let wc else { return false }
        // XCrySDen view scripts (.tcl) apply to the LIVE window instead of
        // replacing its document: the script carries only view state.
        if url.pathExtension.lowercased() == "tcl" {
            wc.loadXcrydenScript(url)
            return true
        }
        do {
            let scene = Scene(loaded: try Parser.load(url))
            wc.loadFile(scene, from: url, format: nil, frameIndex: 0)
            return true
        } catch {
            print("[mcrysden] open failed: \(error)")
            presentFileOperationError(error, title: "Could not open \(url.lastPathComponent)", for: wc)
            return false
        }
    }

    /// Open `url` in a reusable empty viewer window when there is one, else in a
    /// new window. Returns false when the file could not be parsed (the alert has
    /// already been presented by `openFile`).
    @MainActor
    @discardableResult
    func openFileFromSystem(_ url: URL) -> Bool {
        let target = reusableEmptyWindow() ?? makeViewerWindow()
        let ok = openFile(url, into: target)
        target.window.makeKeyAndOrderFront(nil)
        return ok
    }

    /// An already-open window holding no document, reused instead of stacking a
    /// second window on top of the empty one opened at launch.
    @MainActor
    func reusableEmptyWindow() -> MainWindowController? {
        windowRegistry.controllers
            .first { $0.currentSourceURL == nil && $0.scene.atoms.isEmpty }
    }

    /// Opens an empty viewer window, a step away from the active one.
    @MainActor
    @discardableResult
    func makeViewerWindow() -> MainWindowController {
        let neighbour = windowRegistry.active?.window
        let controller = MainWindowController(scene: Scene(), showWindow: false)
        windowRegistry.add(controller)
        // Release the controller only after AppKit is done closing its window.
        controller.onClose = { [weak self, weak controller] in
            DispatchQueue.main.async {
                guard let self, let controller else { return }
                self.windowRegistry.remove(controller)
                self.updateAnalysisCheckmarks()
            }
        }
        controller.present(near: neighbour)
        return controller
    }

    /// File > Revert To Saved: re-read the loaded source and reload it, exactly
    /// as Open does. Disabled when no file is loaded (menu delegate). The
    /// controller owns sourceURL/forcedFormat, so the work happens there.
    @MainActor
    @objc func revertToSaved(_ sender: Any?) {
        mainWC?.revertToSource()
    }

    /// File > Open Recent > <file>: open a recently-viewed document.
    @MainActor
    @objc func openRecentFile(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        openFile(url)
    }

    /// File > Open Recent > Clear Menu: empty the recent-documents list.
    @objc func clearRecentDocuments(_ sender: Any?) {
        NSDocumentController.shared.clearRecentDocuments(nil)
    }

    static func supportsOpenURL(_ url: URL) -> Bool {
        url.hasDirectoryPath || ParseFormat.from(url: url) != nil
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        Self.supportsOpenURL(url)
    }

    /// Edit > Copy Current View — render the live viewport scene/camera to a CGImage
    /// and place it on the general pasteboard. Momentary menu-title change is the
    /// lightweight success/failure feedback (no alert, no status bar).
    @MainActor
    @objc func copyCurrentView(_ sender: Any?) {
        guard let wc = mainWC, let item = sender as? NSMenuItem else { return }
        let size = copyExportSize(for: wc)
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcrysden-clip-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            let image = try wc.exportCurrentView(to: tmp, size: size)
            let pb = NSPasteboard.general
            pb.clearContents()
            let ok = pb.writeObjects([NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))])
            flashCopyResult(item, success: ok)
        } catch {
            print("[mcrysden] copy current view failed: \(error)")
            flashCopyResult(item, success: false)
        }
    }

    /// The image size used by Edit > Copy Current View.
    ///
    /// Normally the live viewport's logical size, matching File > Export. But a
    /// window that has not been laid out yet (copy invoked before the first
    /// layout pass, or from an off-screen/zero-sized window) reports zero -- or
    /// non-finite -- bounds, and `exportCurrentView` then throws with nothing but
    /// a one-second "Copy Failed" flash to show for it. Fall back to the export
    /// panel's configured dimensions so the copy still produces a usable image.
    @MainActor
    func copyExportSize(for wc: MainWindowController) -> CGSize {
        let bounds = wc.viewport.bounds.size
        if bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 {
            return Self.exportSizeForViewport(bounds)
        }
        let fallback = CGSize(width: exportOptions.width, height: exportOptions.height)
        // exportOptions is user-editable; if it is itself degenerate, fall back
        // once more to the exporter's own default square.
        guard (try? Self.validatedExportSize(fallback)) != nil else {
            return CGSize(width: ExportOptions.defaultDimension,
                          height: ExportOptions.defaultDimension)
        }
        return fallback
    }

    /// Briefly change the Copy Current View menu title to confirm (or report) the
    /// copy, then restore the original after a short delay.
    func flashCopyResult(_ item: NSMenuItem, success: Bool) {
        if copyResetOriginal == nil {
            copyResetOriginal = item.title
        }
        item.title = success ? "Copied View" : "Copy Failed"
        copyResetTimer?.invalidate()
        copyResetTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: false) { [weak self, weak item] _ in
            item?.title = self?.copyResetOriginal ?? item?.title ?? "Copy Current View"
            self?.copyResetTimer = nil
            self?.copyResetOriginal = nil
        }
    }
}
