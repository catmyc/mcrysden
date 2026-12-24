import Foundation
import MolEnvParse

/// The frames of an animated file, found in one pass over it. Each of them can then
/// be read on its own, in a time that does not depend on the length of the file.
struct FrameList {
    let url: URL
    let format: ParseFormat
    let frames: [MolEnvFrame]
    /// Says which frames are missing, and why.
    let notice: String?
    private let forceBlocks: Int
    let hasBands: Bool

    /// Returns nil when the format knows no frames. Throws when the file cannot be
    /// read; a file that merely holds no frames gives an empty list.
    init?(_ url: URL, as format: ParseFormat?) throws {
        try validateInputSize(url)
        guard let format = format ?? ParseFormat.from(url: url) else { return nil }
        var found = MolEnvFrames()
        defer { molenv_frames_free(&found) }
        switch format {
        case .axsf, .xsf: molenv_index_axsf(url.path, &found)
        case .pwo: molenv_index_pwo(url.path, &found)
        case .xyz: molenv_index_xyz(url.path, &found)
        case .pdb: molenv_index_pdb(url.path, &found)
        case .orca: molenv_index_marker(url.path, OrcaParser.header, &found)
        default: return nil
        }
        let count = Int(found.count), announced = Int(found.announced)
        let problem = Parser.lastCError(for: url)
        if count == 0, let problem, format != .xsf || announced > 0 { throw problem }

        self.url = url
        self.format = format
        frames = Array(UnsafeBufferPointer(start: found.frames, count: count))
        forceBlocks = Int(found.force_blocks)
        hasBands = found.has_bands != 0
        if count > 0, let problem {
            let missing = announced > 0 ? "Only \(count) of \(announced) frames can be read"
                                        : "Only the first \(count == 1 ? "frame" : "\(count) frames") can be read"
            notice = "\(missing): \(problem.reason)."
        } else {
            notice = nil
        }
    }

    /// The bands of a QE output. They are printed once, for the whole run.
    func bands() throws -> BandStructure? {
        hasBands ? BandParser.parse(try readCappedText(url)) : nil
    }

    /// Reads one frame (0-based), without its bonds.
    func read(_ index: Int, bands: BandStructure?) throws -> LoadedScene {
        guard frames.indices.contains(index) else {
            let range = frames.isEmpty ? "the file has none" : "the file has frames 1 to \(frames.count)"
            throw ParseError.parse(path: url.path, line: 0, reason: "there is no frame \(index + 1); \(range)")
        }
        var frame = frames[index]
        var loaded: LoadedScene
        switch format {
        case .pwo:
            loaded = try Parser.loadPWOFrame(url, frame, forceBlocks: forceBlocks, bands: bands)
        case .orca:
            loaded = try OrcaParser.loadFrame(url, frame)
        case .xyz:
            loaded = try Parser.readWithC(url) { molenv_read_xyz_frame($0, &frame) }
        case .pdb:
            loaded = try Parser.readWithC(url) { molenv_read_pdb_frame($0, &frame) }
        default:
            loaded = try Parser.readWithC(url) { molenv_read_axsf_frame($0, &frame) }
        }
        if loaded.title.isEmpty { loaded.title = url.lastPathComponent }
        if let notice { loaded.notices.append(notice) }
        return loaded
    }
}

/// Random access to the frames of an animated file (AXSF, QE output, ORCA, XYZ, PDB).
///
/// Immutable after creation, so frames may be read from any thread.
final class TrajectoryReader: Sendable {
    let url: URL
    let format: ParseFormat?
    var frameCount: Int { list.frames.count }

    private let file: SourceFile
    private let list: FrameList
    private let bands: BandStructure?

    /// Returns nil when the file is unreadable or holds fewer than two frames.
    init?(url: URL, format: ParseFormat?) {
        guard let file = try? SourceFile.open(url),
              let list = try? FrameList(file.readable, as: format), list.frames.count > 1 else { return nil }
        self.file = file
        self.url = url
        self.format = format
        self.list = list
        bands = try? list.bands()
    }

    /// Decode one frame (0-based). It equals `Parser.load(url, frameIndex: index)`.
    func frame(at index: Int) throws -> LoadedScene {
        var loaded = try file.read { _ in try list.read(index, bands: bands) }
        loaded.findBonds()
        return loaded
    }
}
