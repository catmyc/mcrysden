import Foundation

/// A file as the readers see it: the given file, or an unpacked copy of it if its name
/// ends in ".gz". The readers open a file several times and jump between its frames,
/// which they cannot do in compressed bytes.
final class SourceFile: Sendable {
    /// The largest file that is read, and the largest size after unpacking.
    static let sizeLimit = 200 * 1024 * 1024

    /// The file that the user chose. Errors name this one.
    let original: URL
    /// What the readers open. A copy has the name without ".gz", which selects the format.
    let readable: URL

    static func isCompressed(_ url: URL) -> Bool { url.pathExtension.lowercased() == "gz" }

    static func open(_ url: URL) throws -> SourceFile {
        guard isCompressed(url) else { return SourceFile(url, readable: url) }
        try validateInputSize(url)
        // To open a file takes several steps, so the last copy is kept for the next one.
        let state = try FileManager.default.attributesOfItem(atPath: url.path)
        let version = "\(url.path) \(state[.size] ?? 0) \((state[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        return try lock.withLock {
            if let last, last.version == version { return last.file }
            let copy = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
                .appendingPathComponent(url.deletingPathExtension().lastPathComponent)
            let file = SourceFile(url, readable: copy)   // removes the copy also when unpacking fails
            try unpack(url, to: copy)
            last = (version, file)
            return file
        }
    }

    /// Runs a reader on the file. Its errors name the original.
    func read<Result>(_ reader: (URL) throws -> Result) throws -> Result {
        do {
            return try reader(readable)
        } catch ParseError.parse(_, let line, let reason) {
            throw ParseError.parse(path: original.path, line: line, reason: reason)
        } catch ParseError.io(_, let reason) {
            throw ParseError.io(path: original.path, reason: reason)
        }
    }

    private init(_ original: URL, readable: URL) {
        self.original = original
        self.readable = readable
    }

    deinit {
        if readable != original { try? FileManager.default.removeItem(at: readable.deletingLastPathComponent()) }
    }

    // MARK: Unpacking

    private static let lock = NSLock()
    private static var last: (version: String, file: SourceFile)?

    /// The copies of this run of the app, which are removed at its end.
    private static let folder: URL = {
        atexit { try? FileManager.default.removeItem(at: SourceFile.folder) }
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("mcrysden-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
    }()

    private static func unpack(_ url: URL, to copy: URL) throws {
        func failure(_ reason: String) -> ParseError { .io(path: url.path, reason: reason) }
        let gunzip = Process()
        let output = Pipe()
        gunzip.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        gunzip.arguments = ["-c"]
        gunzip.standardOutput = output
        gunzip.standardError = FileHandle.nullDevice
        var size = 0
        do {
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: copy)
            let file = try FileHandle(forWritingTo: copy)
            defer { try? file.close() }
            gunzip.standardInput = try FileHandle(forReadingFrom: url)
            try gunzip.run()
            while size <= sizeLimit, let part = try output.fileHandleForReading.read(upToCount: 1 << 20), !part.isEmpty {
                size += part.count
                try file.write(contentsOf: part)
            }
        } catch {
            if gunzip.isRunning { gunzip.terminate() }
            throw failure("it cannot be unpacked: \(error.localizedDescription)")
        }
        if size > sizeLimit {
            gunzip.terminate()
            throw failure("it has more than \(sizeLimit >> 20) MB when unpacked, which is the limit")
        }
        gunzip.waitUntilExit()
        guard gunzip.terminationStatus == 0 else { throw failure("it is damaged or not compressed with gzip") }
    }
}

/// The C parsers have no limit of their own, so this comes before every one of them.
func validateInputSize(_ url: URL, cap: Int = SourceFile.sizeLimit) throws {
    let attributes: [FileAttributeKey: Any]
    do {
        attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    } catch {
        throw ParseError.io(path: url.path, reason: "could not inspect file size: \(error.localizedDescription)")
    }
    guard let size = (attributes[.size] as? NSNumber)?.int64Value, size >= 0 else {
        throw ParseError.io(path: url.path, reason: "could not determine file size")
    }
    if size > Int64(cap) {
        throw ParseError.io(path: url.path, reason: "file size \(size) exceeds \(cap) byte limit")
    }
}
