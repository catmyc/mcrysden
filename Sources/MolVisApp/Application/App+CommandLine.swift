import AppKit
import SwiftUI
import UniformTypeIdentifiers
import simd

/// Launch options, the canonical format table and limits shared with the exporters.
extension App {
    struct LaunchOptions {
        var inputURL: URL?
        var stateURL: URL?
        var exportURL: URL?
        var kPathImportURL: URL?
        var format: ParseFormat?
        var frame = -1
        /// MSAA sample-count override. nil = flag omitted (use scene/default);
        /// 1/2/4/8 = explicit override applied in GUI and export.
        var msaaSampleCount: Int? = nil
        /// Publication preset override. nil = flag omitted (use scene/default).
        var preset: PublicationPreset? = nil
        /// Headless single-file conversion target (--convert / --pwi2xsf / --pwo2xsf / --struct2xsf).
        var convertURL: URL?
        /// Headless batch conversion output directory (--convert-all).
        var convertAllURL: URL?
        /// Target structure format for --convert-all (--format <xsf|cif|poscar|xyz|qe|struct|d12>).
        var convertFormat: StructureExportFormat?
        /// Headless script file (--script).
        var scriptURL: URL?
        /// Headless animation export target (--export-anim).
        var exportAnimationURL: URL?
        /// Frames per second for --export-anim (default 10).
        var animFPS: Int = 10
        /// Frame count for --export-anim (--frames K): 0 = every remaining frame,
        /// >0 = at most K frames counted from the start frame (--frame N).
        var animFrameCount: Int = 0
        /// Explicit viewport size for --export-anim (--anim-size WxH).
        var animSize: CGSize?
        /// Electronic-structure display flags: --bands interpolates a k-mesh along
        /// a route; --dos reconstructs the total DOS from a mesh; --band-surf
        /// builds 3D band-surface sheets near the Fermi level from a QE 2D
        /// k-grid (symmetry-reduced meshes are expanded to the full grid) or a
        /// 2D fs.x .bxsf output.
        var bandPlot = false
        var dosPlot = false
        var bandSurf = false
        var electronicFlags: ElectronicStructureFlags {
            ElectronicStructureFlags(bandPlot: bandPlot, dosPlot: dosPlot, bandSurf: bandSurf)
        }
    }

    enum CLIError: Error, CustomStringConvertible {
        case invalid(String)
        var description: String {
            if case .invalid(let message) = self { return message }
            return "invalid arguments"
        }
    }

    /// A single source of truth for every supported format: its force-flag, the file
    /// extensions (primary first) the Open panel offers, and the parser to use.
    /// `formatFlags`, `forcedFormat`, the Open panel, --help and the help window are all
    /// derived from this table so they can never drift apart.
    struct FormatInfo {
        let flag: String
        let name: String
        let extensions: [String]
        let format: ParseFormat
    }

    static let formatTable: [FormatInfo] = [
        FormatInfo(flag: "--xsf", name: "XCrySDen structure (XSF)",
                   extensions: ["xsf", "xsf.gz"], format: .xsf),
        FormatInfo(flag: "--axsf", name: "XCrySDen animation (AXSF)",
                   extensions: ["axsf"], format: .axsf),
        FormatInfo(flag: "--xyz", name: "XYZ coordinates",
                   extensions: ["xyz"], format: .xyz),
        FormatInfo(flag: "--pdb", name: "Protein Data Bank (PDB)",
                   extensions: ["pdb"], format: .pdb),
        FormatInfo(flag: "--pwi", name: "Quantum ESPRESSO input",
                   extensions: ["pwi", "in", "inp"], format: .pwi),
        FormatInfo(flag: "--pwo", name: "Quantum ESPRESSO output",
                   extensions: ["pwo", "out"], format: .pwo),
        FormatInfo(flag: "--cif", name: "Crystallographic Information File (CIF)",
                   extensions: ["cif"], format: .cif),
        FormatInfo(flag: "--poscar", name: "VASP structure (POSCAR, CONTCAR)",
                   extensions: ["poscar", "contcar", "vasp"], format: .poscar),
        FormatInfo(flag: "--cube", name: "Gaussian cube",
                   extensions: ["cube", "g98"], format: .cube),
        FormatInfo(flag: "--bxsf", name: "Fermi surface (BXSF)",
                   extensions: ["bxsf", "bxsf.gz"], format: .bxsf),
        FormatInfo(flag: "--struct", name: "WIEN2k structure",
                   extensions: ["struct"], format: .struct_),
        FormatInfo(flag: "--crystal", name: "CRYSTAL input",
                   extensions: ["r1"], format: .crystal),
        FormatInfo(flag: "--orca", name: "ORCA output",
                   extensions: ["orca"], format: .orca),
        FormatInfo(flag: "--fhi", name: "FHI-aims structure",
                   extensions: ["fhi", "coord"], format: .fhi),
        FormatInfo(flag: "--bands", name: "Quantum ESPRESSO band structure",
                   extensions: ["bands"], format: .bands),
        FormatInfo(flag: "--dos-table", name: "Density of states",
                   extensions: ["dos", "pdos", "pdos_tot"], format: .dos),
        FormatInfo(flag: "--gzmat", name: "Gaussian Z-matrix",
                   extensions: ["gzmat", "zmat"], format: .gzmat),
        FormatInfo(flag: "--crystal-band", name: "CRYSTAL band structure",
                   extensions: ["band", "fort9"], format: .crystalBand),
        FormatInfo(flag: "--crystal-dos", name: "CRYSTAL density of states",
                   extensions: ["doss", "fort8"], format: .crystalDOS)
    ]

    /// Force-format flags (take no value).
    static let formatFlags: Set<String> = Set(formatTable.map { $0.flag })

    /// All extensions the Open panel should offer, in display order (primary
    /// extension of each format first, then alternates).
    static let openPanelExtensions: [String] = {
        var seen = Set<String>()
        return formatTable.flatMap { $0.extensions }.compactMap { advertised in
            // NSOpenPanel matches the final extension, so `xsf.gz`/`bxsf.gz` must
            // contribute `gz`; Parser.from validates the inner extension after open.
            let ext = advertised.split(separator: ".").last.map(String.init) ?? advertised
            return seen.insert(ext).inserted ? ext : nil
        }
    }()

    static func parseArguments(_ args: [String]) throws -> LaunchOptions {
        try ArgumentParser.parse(args)
    }

    /// Maps the value of `--format` to a structure format.
    static func parseConvertFormat(_ raw: String) -> StructureExportFormat? {
        switch raw.lowercased() {
        case "xsf": return .xsf
        case "cif": return .cif
        case "poscar": return .poscar
        case "xyz": return .xyz
        case "qe": return .qeInput
        case "struct": return .wienStruct
        case "d12", "crystal": return .crystal03
        default: return nil
        }
    }

    static let convertFormatFlags = ["xsf", "cif", "poscar", "xyz", "qe", "struct", "d12"]

    /// Inverse of `parseConvertFormat`, so a diagnostic names the same spelling
    /// the user typed on the command line.
    static func convertFormatName(_ format: StructureExportFormat) -> String {
        switch format {
        case .xsf: return "xsf"
        case .cif: return "cif"
        case .poscar: return "poscar"
        case .xyz: return "xyz"
        case .qeInput: return "qe"
        case .wienStruct: return "struct"
        case .crystal95, .crystal98, .crystal03, .crystalNew: return "d12"
        }
    }

    /// Parse a `--anim-size WxH` value into a CGSize. Returns nil on any malformed input.
    static func parseAnimSize(_ raw: String) -> CGSize? {
        let parts = raw.lowercased().split(separator: "x").map(String.init)
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0 else {
            return nil
        }
        guard w <= AnimationExporter.maxDimension, h <= AnimationExporter.maxDimension else {
            return nil
        }
        let pixels = w.multipliedReportingOverflow(by: h)
        guard !pixels.overflow, pixels.partialValue <= AnimationExporter.maxTotalPixels else {
            return nil
        }
        return CGSize(width: w, height: h)
    }

    /// The frame range exported by `--export-anim`.
    ///
    /// `--frame N` is the 0-based STARTING frame (default 0) and `--frames K`
    /// bounds how many frames follow it (0 = every remaining frame). Both flags
    /// were previously parsed and then dropped by the animation path, which
    /// always exported the whole file from frame 0. An out-of-range start throws
    /// rather than exporting something the user did not ask for.
    static func animationFrameRange(total: Int, startFrame: Int, frameCount: Int,
                                    name: String) throws -> Range<Int> {
        guard total > 0 else { throw CLIError.invalid("\(name) contains no frames") }
        let start = startFrame < 0 ? 0 : startFrame
        guard start < total else {
            throw CLIError.invalid("--frame \(start) is out of range for \(name) (\(total) frame(s))")
        }
        let remaining = total - start
        let count = frameCount > 0 ? min(frameCount, remaining) : remaining
        guard count <= AnimationExporter.maxFrameCount else {
            throw CLIError.invalid("animation frame count exceeds the cap of \(AnimationExporter.maxFrameCount)")
        }
        return start..<(start + count)
    }

    static let supportedExportExtensions: Set<String> = ["png", "pdf", "svg", "eps", "ps"]

    static let stateContentType = UTType(filenameExtension: "mvis-state")!

    static let exportContentTypes: [UTType] = [
        .png, .pdf,
        UTType(filenameExtension: "svg")!,
        UTType(filenameExtension: "eps")!,
        UTType(filenameExtension: "ps")!,
    ]

    static let maxExportDimension: CGFloat = 16_384

    /// Total-pixel ceiling for offscreen graph/bitmap allocation. Matches the per-frame
    /// export cap so a 16384×16384 (or any Int-overflowing) graph size is refused with a
    /// clear error instead of trapping on the Int cast or hanging on a huge allocation.
    static let maxExportTotalPixels = 16_000_000

    /// Validate an export size for offscreen graph/bitmap allocation: must be finite,
    /// positive, representable as Int on each axis, within the per-axis cap, and the
    /// total pixel count must not overflow Int or exceed the ceiling. Returns the
    /// validated (width, height) as Int so callers never trap on an Int cast or
    /// allocate a pathological buffer. Used by every graph route before its first
    /// CGContext/NSBitmapImageRep allocation (DOSExporter mirrors this inside render()).
    static func validatedExportSize(_ size: CGSize) throws -> (width: Int, height: Int) {
        let w = size.width, h = size.height
        guard w.isFinite, h.isFinite else {
            throw CLIError.invalid("export size must be finite")
        }
        guard w > 0, h > 0 else {
            throw CLIError.invalid("export size must be positive")
        }
        guard w <= maxExportDimension, h <= maxExportDimension,
              w <= CGFloat(Int.max), h <= CGFloat(Int.max) else {
            throw CLIError.invalid("export size exceeds allowable dimensions")
        }
        let iw = Int(w.rounded()), ih = Int(h.rounded())
        // Re-check after rounding: 0.4 → 0 is a degenerate, non-drawable size.
        guard iw >= 1, ih >= 1 else {
            throw CLIError.invalid("export size rounds to zero pixels")
        }
        let total = iw.multipliedReportingOverflow(by: ih)
        guard !total.overflow, total.partialValue <= maxExportTotalPixels else {
            throw CLIError.invalid("export pixel count exceeds the allowed maximum")
        }
        return (iw, ih)
    }

    /// Shown by `--help` and in the About panel.
    static let appVersion = "1.2.18"
}
