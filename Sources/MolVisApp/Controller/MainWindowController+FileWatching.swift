import AppKit
import MetalKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// External-change detection and the reload prompt.
extension MainWindowController {
    // MARK: - File watching

    /// Begin (or restart) watching `url` for disk changes. Idempotent: any prior
    /// watcher is cancelled first. No-op when the file can't be opened (e.g. gone).
    func startFileWatching(_ url: URL) {
        stopFileWatching()
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        fileWatchDescriptor = fd
        fileWatchInode = Self.inodeOf(url) ?? 0
        fileWatchToken += 1
        let token = fileWatchToken
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename, .revoke],
            queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.handleWatchEvent(source.data, url: url, token: token)
        }
        source.setCancelHandler {
            // Unconditionally close our captured descriptor exactly once, even if
            // the controller has been released before the async handler runs.
            close(fd)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.fileWatchDescriptor == fd else { return }
                self.fileWatchDescriptor = -1
            }
        }
        source.resume()
        fileWatchDescriptor = fd
        fileWatchSource = source
    }

    /// Cancel any active file watcher and dismiss the reload prompt.
    func stopFileWatching() {
        fileWatchDebounce?.invalidate()
        fileWatchDebounce = nil
        fileWatchToken += 1
        dismissReloadPrompt()
        if let source = fileWatchSource {
            source.cancel()
            fileWatchSource = nil
        }
    }

    func handleWatchEvent(_ event: DispatchSource.FileSystemEvent, url: URL, token: Int) {
        guard token == fileWatchToken else { return }
        // Delete/rename/revoke: the inode we opened is gone.
        if event.contains(.delete) || event.contains(.rename) || event.contains(.revoke) {
            // A delete/rename is often an atomic replace (write temp + rename, or
            // truncate + rewrite). If a new file now lives at the same path with a
            // different inode, re-open on the new inode and prompt for reload.
            if let inode = Self.inodeOf(url), inode != 0, inode != fileWatchInode {
                fileWatchSource?.cancel()
                fileWatchSource = nil
                fileWatchDebounce?.invalidate()
                startFileWatching(url)
                scheduleReloadPrompt(url: url, isDelete: false, token: fileWatchToken)
                return
            }
            fileWatchSource?.cancel()
            fileWatchSource = nil
            scheduleReloadPrompt(url: url, isDelete: true, token: token)
            return
        }
        // Write/extend: content changed.
        scheduleReloadPrompt(url: url, isDelete: false, token: token)
    }

    func scheduleReloadPrompt(url: URL, isDelete: Bool, token: Int) {
        fileWatchDebounce?.invalidate()
        fileWatchDebounce = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            guard let self, self.fileWatchToken == token else { return }
            self.showReloadPrompt(url: url, isDelete: isDelete)
        }
    }

    func showReloadPrompt(url: URL, isDelete: Bool) {
        dismissReloadPrompt()
        reloadPromptIsDelete = isDelete
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 44),
                            styleMask: [.nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = NSColor.windowBackgroundColor
        panel.level = .floating
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 44))
        container.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: isDelete
            ? "\(url.lastPathComponent) was deleted or moved."
            : "\(url.lastPathComponent) changed on disk.")
        label.font = .systemFont(ofSize: 12)
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        let button = NSButton(title: isDelete ? "OK" : "Reload", target: nil, action: nil)
        button.bezelStyle = .rounded
        button.translatesAutoresizingMaskIntoConstraints = false
        button.target = self
        button.action = isDelete ? #selector(dismissReloadPromptObjC) : #selector(confirmReloadFromPrompt)
        container.addSubview(button)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            button.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            button.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            button.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 12),
        ])
        panel.contentView = container
        reloadPromptWindow = panel
        window.addChildWindow(panel, ordered: .above)
        positionReloadPrompt()
    }

    func positionReloadPrompt() {
        guard let panel = reloadPromptWindow else { return }
        let wf = window.frame
        let size = panel.frame.size
        panel.setFrame(NSRect(x: wf.origin.x + wf.width - size.width - 12,
                              y: wf.origin.y + wf.height - size.height - 36,
                              width: size.width, height: size.height), display: false)
    }

    @objc func confirmReloadFromPrompt(_ sender: Any?) {
        dismissReloadPrompt()
        revertToSource()
    }

    @objc func dismissReloadPromptObjC(_ sender: Any?) {
        dismissReloadPrompt()
    }

    func dismissReloadPrompt() {
        reloadPromptWindow?.parent?.removeChildWindow(reloadPromptWindow!)
        reloadPromptWindow?.orderOut(nil)
        reloadPromptWindow = nil
    }

    static func inodeOf(_ url: URL) -> UInt64? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let inode = attrs[.systemFileNumber] as? NSNumber else { return nil }
        return inode.uint64Value
    }
}
