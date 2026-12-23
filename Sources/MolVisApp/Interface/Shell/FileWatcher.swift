import Foundation

/// Reports when a file is rewritten, replaced or removed. Changes that follow each other closely
/// are reported once, when they are over. It stops when it is released.
final class FileWatcher {
    enum Change { case modified, removed }

    private static let quietTime: TimeInterval = 0.6

    private let url: URL
    private let onChange: (Change) -> Void
    private var source: DispatchSourceFileSystemObject?
    private var report: DispatchWorkItem?
    /// The watched file has left the path since the last report.
    private var isGone = false

    init(url: URL, onChange: @escaping (Change) -> Void) {
        self.url = url
        self.onChange = onChange
        startObserving()
    }

    deinit {
        source?.cancel()
        report?.cancel()
    }

    /// Follows the file that is at the path now. Returns false if there is none.
    @discardableResult
    private func startObserving() -> Bool {
        source?.cancel()
        source = nil
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return false }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename, .revoke], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            if !source.data.isDisjoint(with: [.delete, .rename, .revoke]) { isGone = true }
            reportSoon()
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        return true
    }

    /// Many programs save by writing a new file and moving it over the old one. That looks like a
    /// removal at first, so look again once things are quiet.
    private func reportSoon() {
        report?.cancel()
        let report = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let isRemoved = isGone && !startObserving()
            isGone = false
            onChange(isRemoved ? .removed : .modified)
            if isRemoved { waitForReturn() }
        }
        self.report = report
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quietTime, execute: report)
    }

    /// A calculation that starts again often deletes its output file and writes a new one.
    private func waitForReturn() {
        let look = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if startObserving() { reportSoon() } else { waitForReturn() }
        }
        report = look
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: look)
    }
}
