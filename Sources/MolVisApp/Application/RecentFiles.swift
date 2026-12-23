import Foundation

/// The files opened last, newest first. AppKit keeps such a list for bundled apps only, and
/// `mcrysden` is a plain executable.
enum RecentFiles {
    private static let listKey = "mcrysden.recentFiles"
    private static let lastKey = "mcrysden.lastOpenedURL"
    private static let limit = 10

    /// Leaves out files that are gone, for example on a disk that is not connected.
    static var urls: [URL] {
        paths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Names to list the files by. Calculations often write the same file name in many folders, so
    /// equal names get their folder behind them.
    static func names(of urls: [URL]) -> [String] {
        let groups = Dictionary(grouping: urls, by: \.lastPathComponent)
        return urls.map { url in
            let name = url.lastPathComponent
            guard let group = groups[name], group.count > 1 else { return name }
            return "\(name) — \(url.deletingLastPathComponent().lastPathComponent)"
        }
    }

    /// The file to show again at the next launch. Clearing the list keeps it.
    static var last: URL? {
        guard let path = UserDefaults.standard.string(forKey: lastKey),
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    static func note(_ url: URL) {
        let path = url.standardizedFileURL.path
        let others = paths.filter { $0 != path }
        UserDefaults.standard.set(Array(([path] + others).prefix(limit)), forKey: listKey)
        UserDefaults.standard.set(path, forKey: lastKey)
    }

    static func clear() { UserDefaults.standard.removeObject(forKey: listKey) }

    /// Keeps a file that cannot be read from being opened again at every launch.
    static func forgetLast() { UserDefaults.standard.removeObject(forKey: lastKey) }

    private static var paths: [String] { UserDefaults.standard.stringArray(forKey: listKey) ?? [] }
}
