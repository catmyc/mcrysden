import Foundation

/// Notices when another program changes the open file.
extension MainWindowController {
    func startFileWatching(_ url: URL) {
        stopFileWatching()
        fileWatcher = FileWatcher(url: url) { [weak self] change in self?.fileDidChange(url, change) }
    }

    func stopFileWatching() {
        fileWatcher = nil
        shell.model.dismissNotice(on: .fileChange)
    }

    private func fileDidChange(_ url: URL, _ change: FileWatcher.Change) {
        let name = url.lastPathComponent
        switch change {
        case .modified:
            shell.model.show(Notice(subject: .fileChange, symbol: "arrow.triangle.2.circlepath",
                                    text: "\(name) has changed on disk.",
                                    action: ("Reload", { [weak self] in self?.reloadChangedFile() })))
        case .removed:
            shell.model.show(Notice(subject: .fileChange, symbol: "questionmark.folder",
                                    text: "\(name) was moved or deleted."))
        }
    }
}
