import AppKit
import SwiftUI
import UniformTypeIdentifiers
import simd

/// Command-line grammar, the canonical format table and generated help.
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
        /// Whether --msaa was seen at all. Used to reject duplicate --msaa
        /// flags regardless of the first value.
        var msaaSeen = false
        /// Publication preset override. nil = flag omitted (use scene/default).
        var preset: PublicationPreset? = nil
        var help = false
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
    /// `formatFlags`, `forcedFormat`, the Open panel and --help are all derived from
    /// this table so they can never drift apart.
    struct FormatInfo {
        let flag: String
        let extensions: [String]
        let format: ParseFormat
    }

    static let formatTable: [FormatInfo] = [
        FormatInfo(flag: "--xsf",     extensions: ["xsf", "xsf.gz"],             format: .xsf),
        FormatInfo(flag: "--axsf",    extensions: ["axsf"],                      format: .axsf),
        FormatInfo(flag: "--xyz",     extensions: ["xyz"],                       format: .xyz),
        FormatInfo(flag: "--pdb",     extensions: ["pdb"],                       format: .pdb),
        FormatInfo(flag: "--pwi",     extensions: ["pwi", "in", "inp"],          format: .pwi),
        FormatInfo(flag: "--pwo",     extensions: ["pwo", "out"],                format: .pwo),
        FormatInfo(flag: "--cif",     extensions: ["cif"],                       format: .cif),
        FormatInfo(flag: "--poscar",  extensions: ["poscar", "contcar", "vasp"], format: .poscar),
        FormatInfo(flag: "--cube",    extensions: ["cube", "g98"],               format: .cube),
        FormatInfo(flag: "--bxsf",    extensions: ["bxsf", "bxsf.gz"],           format: .bxsf),
        FormatInfo(flag: "--struct",  extensions: ["struct"],                    format: .struct_),
        FormatInfo(flag: "--crystal", extensions: ["r1"],                        format: .crystal),
        FormatInfo(flag: "--orca",    extensions: ["orca"],                      format: .orca),
        FormatInfo(flag: "--fhi",     extensions: ["fhi", "coord"],              format: .fhi),
        FormatInfo(flag: "--bands",   extensions: ["bands"],                     format: .bands),
        FormatInfo(flag: "--dos-table", extensions: ["dos", "pdos", "pdos_tot"], format: .dos),
        FormatInfo(flag: "--gzmat",   extensions: ["gzmat", "zmat"],             format: .gzmat),
        FormatInfo(flag: "--crystal-band", extensions: ["band", "fort9"],        format: .crystalBand),
        FormatInfo(flag: "--crystal-dos", extensions: ["doss", "fort8"],         format: .crystalDOS),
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

    /// True when the command line asks for the usage text. Checked before full
    /// parsing so `--help` short-circuits every other flag and all validation.
    /// `--` still terminates option parsing, matching `parseArguments`.
    static func requestsHelp(_ args: [String]) -> Bool {
        for argument in args {
            if argument == "--" { return false }
            if argument == "--help" || argument == "-h" { return true }
        }
        return false
    }

    static func parseArguments(_ args: [String]) throws -> LaunchOptions {
        var options = LaunchOptions()
        var positionals: [String] = []
        var forced: ParseFormat?
        var index = 0
        var optionsEnded = false
        var convertVerbSeen = false
        var convertRequiresXSF = false
        var fpsSeen = false
        var framesSeen = false
        var animSizeSeen = false
        while index < args.count {
            let argument = args[index]
            if !optionsEnded && argument == "--" {
                optionsEnded = true
            } else if !optionsEnded && (argument == "--help" || argument == "-h") {
                // --help short-circuits: return immediately so no later flag and
                // none of the post-loop consistency checks can turn a request for
                // the usage text into an error exit.
                options.help = true
                return options
            } else if !optionsEnded && argument == "--convert" {
                guard !convertVerbSeen, options.convertURL == nil,
                      index + 1 < args.count, !args[index + 1].hasPrefix("--") else {
                    throw CLIError.invalid("--convert requires exactly one output path")
                }
                convertVerbSeen = true
                index += 1
                options.convertURL = URL(fileURLWithPath: args[index])
            } else if !optionsEnded && argument == "--convert-all" {
                guard options.convertAllURL == nil,
                      index + 1 < args.count, !args[index + 1].hasPrefix("--") else {
                    throw CLIError.invalid("--convert-all requires exactly one output directory")
                }
                index += 1
                options.convertAllURL = URL(fileURLWithPath: args[index])
            } else if !optionsEnded && argument == "--format" {
                guard options.convertFormat == nil,
                      index + 1 < args.count, !args[index + 1].hasPrefix("--"),
                      let fmt = parseConvertFormat(args[index + 1]) else {
                    throw CLIError.invalid("--format requires one of: " + convertFormatFlags.joined(separator: ", "))
                }
                index += 1
                options.convertFormat = fmt
            } else if !optionsEnded && argument == "--script" {
                guard options.scriptURL == nil,
                      index + 1 < args.count, !args[index + 1].hasPrefix("--") else {
                    throw CLIError.invalid("--script requires exactly one file path")
                }
                index += 1
                options.scriptURL = URL(fileURLWithPath: args[index])
            } else if !optionsEnded && argument == "--export-anim" {
                guard options.exportAnimationURL == nil,
                      index + 1 < args.count, !args[index + 1].hasPrefix("--") else {
                    throw CLIError.invalid("--export-anim requires exactly one output path")
                }
                index += 1
                options.exportAnimationURL = URL(fileURLWithPath: args[index])
            } else if !optionsEnded && argument == "--fps" {
                guard !fpsSeen, index + 1 < args.count,
                      let value = Int(args[index + 1]), value >= 1, value <= 600 else {
                    throw CLIError.invalid("--fps requires an integer in 1...600")
                }
                fpsSeen = true
                index += 1
                options.animFPS = value
            } else if !optionsEnded && argument == "--frames" {
                // 0 = every remaining frame (the default); >0 = at most K frames.
                guard !framesSeen, index + 1 < args.count,
                      let value = Int(args[index + 1]), value >= 0, value <= Int(Int32.max) else {
                    throw CLIError.invalid("--frames requires a non-negative 32-bit integer")
                }
                framesSeen = true
                index += 1
                options.animFrameCount = value
            } else if !optionsEnded && argument == "--anim-size" {
                guard !animSizeSeen, index + 1 < args.count,
                      let size = parseAnimSize(args[index + 1]) else {
                    throw CLIError.invalid("--anim-size requires WxH (e.g. 640x480)")
                }
                animSizeSeen = true
                index += 1
                options.animSize = size
            } else if !optionsEnded && argument == "--pwi2xsf" {
                guard !convertVerbSeen, options.convertURL == nil,
                      index + 1 < args.count, !args[index + 1].hasPrefix("--") else {
                    throw CLIError.invalid("--pwi2xsf requires exactly one .xsf output path")
                }
                convertVerbSeen = true
                index += 1
                options.convertURL = URL(fileURLWithPath: args[index])
                guard forced == nil else { throw CLIError.invalid("multiple force-format flags are not allowed") }
                forced = .pwi
                convertRequiresXSF = true
            } else if !optionsEnded && argument == "--pwo2xsf" {
                guard !convertVerbSeen, options.convertURL == nil,
                      index + 1 < args.count, !args[index + 1].hasPrefix("--") else {
                    throw CLIError.invalid("--pwo2xsf requires exactly one .xsf output path")
                }
                convertVerbSeen = true
                index += 1
                options.convertURL = URL(fileURLWithPath: args[index])
                guard forced == nil else { throw CLIError.invalid("multiple force-format flags are not allowed") }
                forced = .pwo
                convertRequiresXSF = true
            } else if !optionsEnded && argument == "--struct2xsf" {
                guard !convertVerbSeen, options.convertURL == nil,
                      index + 1 < args.count, !args[index + 1].hasPrefix("--") else {
                    throw CLIError.invalid("--struct2xsf requires exactly one .xsf output path")
                }
                convertVerbSeen = true
                index += 1
                options.convertURL = URL(fileURLWithPath: args[index])
                guard forced == nil else { throw CLIError.invalid("multiple force-format flags are not allowed") }
                forced = .struct_
                convertRequiresXSF = true
            } else if !optionsEnded && argument == "--export" {
                guard options.exportURL == nil, index + 1 < args.count, !args[index + 1].hasPrefix("--") else {
                    throw CLIError.invalid("--export requires exactly one output path")
                }
                index += 1
                options.exportURL = URL(fileURLWithPath: args[index])
            } else if !optionsEnded && argument == "--kpath" {
                guard options.kPathImportURL == nil, index + 1 < args.count, !args[index + 1].hasPrefix("--") else {
                    throw CLIError.invalid("--kpath requires exactly one file path")
                }
                index += 1
                options.kPathImportURL = URL(fileURLWithPath: args[index])
            } else if !optionsEnded && argument == "--frame" {
                guard options.frame == -1, index + 1 < args.count,
                      let frame = Int(args[index + 1]), frame >= 0, frame <= Int(Int32.max) else {
                    throw CLIError.invalid("--frame requires one non-negative 32-bit integer")
                }
                index += 1
                options.frame = frame
            } else if !optionsEnded && argument == "--msaa" {
                // A separate seen flag tracks duplicates: --msaa is now always stored
                // (1 is an explicit Off override), so msaaSeen still guards repeats.
                guard !options.msaaSeen, index + 1 < args.count,
                      let value = Int(args[index + 1]), [1, 2, 4, 8].contains(value) else {
                    throw CLIError.invalid("--msaa requires a value of 1, 2, 4, or 8")
                }
                options.msaaSeen = true
                index += 1
                // 1 is an explicit Off override: store it so it overrides a scene
                // default (e.g. 4x from a loaded state). nil means the flag was omitted.
                options.msaaSampleCount = value
            } else if !optionsEnded && argument == "--preset" {
                guard options.preset == nil, index + 1 < args.count,
                      let preset = PublicationPreset(rawValue: args[index + 1]) else {
                    throw CLIError.invalid("--preset requires one of: " + PublicationPreset.allCases.map { $0.rawValue }.joined(separator: ", "))
                }
                index += 1
                options.preset = preset
            } else if !optionsEnded && argument == "--band-surf" {
                guard !options.bandSurf else {
                    throw CLIError.invalid("--band-surf may be given only once")
                }
                options.bandSurf = true
            } else if !optionsEnded && argument == "--dos" {
                guard !options.dosPlot else {
                    throw CLIError.invalid("--dos may be given only once")
                }
                options.dosPlot = true
            } else if !optionsEnded && argument == "--bands" {
                guard forced == nil, !options.bandPlot else {
                    throw CLIError.invalid("multiple force-format flags are not allowed")
                }
                options.bandPlot = true
                forced = .bands
            } else if !optionsEnded, let info = formatTable.first(where: { $0.flag == argument }) {
                guard forced == nil else { throw CLIError.invalid("multiple force-format flags are not allowed") }
                forced = info.format
            } else if !optionsEnded && argument.hasPrefix("-") {
                throw CLIError.invalid("unknown option: \(argument)")
            } else {
                positionals.append(argument)
            }
            index += 1
        }
        guard positionals.count <= 2 else { throw CLIError.invalid("too many positional arguments") }
        if let first = positionals.first { options.inputURL = URL(fileURLWithPath: first) }
        if options.frame != -1 {
            guard options.inputURL != nil else { throw CLIError.invalid("--frame requires an input file") }
        }
        if forced != nil, options.inputURL == nil {
            throw CLIError.invalid("force-format flags require an input file")
        }
        if positionals.count == 1, positionals[0].lowercased().hasSuffix(".mvis-state") {
            throw CLIError.invalid("a state file requires an input file")
        }
        if positionals.count == 2 {
            guard positionals[1].lowercased().hasSuffix(".mvis-state") else {
                throw CLIError.invalid("second positional argument must be a .mvis-state file")
            }
            options.stateURL = URL(fileURLWithPath: positionals[1])
        }
        options.format = forced
        if let output = options.exportURL {
            guard options.inputURL != nil else { throw CLIError.invalid("--export requires an input file") }
            guard supportedExportExtensions.contains(output.pathExtension.lowercased()) else {
                throw CLIError.invalid("unsupported export extension: \(output.pathExtension)")
            }
        }
        if let kpathURL = options.kPathImportURL {
            guard options.inputURL != nil else { throw CLIError.invalid("a structure file is required to import a k-path") }
            for protected in [options.inputURL, options.stateURL].compactMap({ $0 }) where sameFile(kpathURL, protected) {
                throw CLIError.invalid("--kpath file aliases the input or state file: \(protected.path)")
            }
        }
        // Single action per invocation: --export, --convert, --convert-all, --script
        // and --export-anim are mutually exclusive.
        let actionCount = [options.exportURL, options.convertURL, options.convertAllURL,
                           options.scriptURL, options.exportAnimationURL].compactMap { $0 }.count
        guard actionCount <= 1 else {
            throw CLIError.invalid("only one of --export, --convert, --convert-all, --script, --export-anim may be used at once")
        }
        if let convertURL = options.convertURL {
            guard options.inputURL != nil else { throw CLIError.invalid("--convert requires an input file") }
            // `--format` names an OUTPUT structure format
            // (xsf|cif|poscar|xyz|qe|struct|d12),
            // and single-file `--convert` already derives its output format from
            // the output extension -- so the flag has nothing left to select and
            // was previously dropped in silence. It is now accepted only when it
            // agrees with the extension; a contradiction such as
            // `--convert out.cif --format xsf` names two different targets and is
            // rejected instead of quietly writing one of them. (The INPUT parser is
            // chosen by the force-format flags --xsf/--pwi/..., which --convert
            // already honors through `options.format`.)
            if let requested = options.convertFormat {
                guard let fromExtension = Converter.outputFormat(forExtension: convertURL.pathExtension) else {
                    throw CLIError.invalid("unsupported --convert output extension: \(convertURL.pathExtension)")
                }
                guard fromExtension == requested else {
                    throw CLIError.invalid("--format \(convertFormatName(requested)) conflicts with the --convert output "
                                           + "extension .\(convertURL.pathExtension.lowercased()) "
                                           + "(\(convertFormatName(fromExtension))); --format selects the output format "
                                           + "for --convert-all only")
                }
            }
            if convertRequiresXSF {
                guard convertURL.pathExtension.lowercased() == "xsf" else {
                    throw CLIError.invalid("--pwi2xsf/--pwo2xsf/--struct2xsf require an .xsf output path")
                }
            }
            for protected in [options.inputURL, options.stateURL].compactMap({ $0 }) where sameFile(convertURL, protected) {
                throw CLIError.invalid("--convert output aliases the input or state file: \(protected.path)")
            }
        }
        if let convertAllURL = options.convertAllURL {
            guard options.inputURL != nil else { throw CLIError.invalid("--convert-all requires an input directory as the positional argument") }
            guard options.convertFormat != nil else {
                throw CLIError.invalid("--convert-all requires --format <\(convertFormatFlags.joined(separator: "|"))>")
            }
            for protected in [options.inputURL, options.stateURL].compactMap({ $0 }) where sameFile(convertAllURL, protected) {
                throw CLIError.invalid("--convert-all output directory aliases the input: \(protected.path)")
            }
        }
        if let animURL = options.exportAnimationURL {
            guard options.inputURL != nil else { throw CLIError.invalid("--export-anim requires an input file") }
            guard ["gif", "apng", "mp4"].contains(animURL.pathExtension.lowercased()) else {
                throw CLIError.invalid("--export-anim requires a .gif, .apng, or .mp4 output path")
            }
        } else {
            // Animation qualifiers only bound the animation loop; anywhere else
            // they would be accepted and silently ignored, the exact class of bug
            // these checks exist to prevent.
            if framesSeen { throw CLIError.invalid("--frames requires --export-anim") }
            if fpsSeen { throw CLIError.invalid("--fps requires --export-anim") }
            if animSizeSeen { throw CLIError.invalid("--anim-size requires --export-anim") }
        }
        // `--format` names an OUTPUT structure format and only selects one for
        // `--convert`/`--convert-all`; with any other action it is meaningless
        // and must not be silently dropped.
        if options.convertFormat != nil, options.convertURL == nil, options.convertAllURL == nil {
            throw CLIError.invalid("--format requires --convert or --convert-all")
        }
        if options.bandSurf && options.bandPlot {
            throw CLIError.invalid("--band-surf cannot be combined with --bands; they select different plots")
        }
        if (options.bandPlot || options.dosPlot || options.bandSurf), options.inputURL == nil {
            throw CLIError.invalid("--bands/--dos/--band-surf require an input file")
        }
        return options
    }

    /// Maps the `--format <xsf|cif|poscar|xyz|qe>` value to a structure format.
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

    /// Current app version, surfaced in --help output.
    static let appVersion = "1.2.18"

    static func printHelp() {
        // Help text is GENERATED from the format table so flags, extensions and the
        // units note can never drift out of sync with the parser.
        let exts = formatTable.flatMap { $0.extensions }.joined(separator: " ")
        let flags = formatTable.map { $0.flag }.joined(separator: " ")
        print("""
        mcrysden v\(appVersion) — native macOS crystal/molecule viewer (Metal).
        Usage:
          mcrysden                                    # empty viewer
          mcrysden <file>                             # open a structure (by extension)
          mcrysden <file> <state.mvis-state>           # open with saved state
          mcrysden <qe-output> --bands                 # plot bands; a k-mesh is interpolated along the default (or --kpath) route
          mcrysden <qe-output> --dos                   # reconstruct the total DOS from a uniform band mesh
          mcrysden <qe-output|.bxsf> --band-surf        # 3D band-surface plot near the Fermi level (2D k-grid, incl. symmetry-reduced meshes)
          mcrysden <file> --export out.png             # headless raster render
          mcrysden <file> --export out.pdf             # true vector export with a raster structure layer (pdf, svg); raster-backed container (eps, ps)
          mcrysden <file> --kpath route.kpf            # import a k-path (QE K_POINTS, VASP KPOINTS, Wannier90 kpoint_path, XCrySDen KPF)
          mcrysden <file> --convert out.xsf             # headless structure conversion (format by output extension)
          mcrysden <file> --convert-all dir --format xsf # headless batch conversion of a directory
          mcrysden <file> --pwi2xsf out.xsf             # convert a QE input to XSF
          mcrysden <file> --pwo2xsf out.xsf             # convert QE output to XSF
          mcrysden <file> --struct2xsf out.xsf          # convert WIEN2k .struct to XSF
          mcrysden <file> --export-anim out.gif         # headless animation export (.gif/.apng/.mp4)
          mcrysden <file> --script script.mvs           # run a headless script
          mcrysden --help
        Input formats are chosen by extension (\(exts)). Angstrom-based input
        (.cube/.bxsf/.struct) is kept in Angstrom; Bohr-based input is converted.
        Override the extension with a flag (any one):
          \(flags)
        For animated files (AXSF ANIMSTEPS, QE .pwo ionic steps, Orca opt cycles),
        open a specific frame with --frame N (0-based frame index).
        Export format is chosen by extension: .png (raster) or .pdf/.svg (true vector with raster structure layer) or .eps/.ps (raster-backed containers).
        Control multisampled antialiasing with --msaa 1|2|4|8 (1 = explicit Off override; omit to use scene default).
        Apply rendering-quality settings with --preset default|journal|presentation|print.
        --bands forces the QE bands parse and interpolates a mesh along the route;
        --dos-table (above) force-parses dos.x/projwfc.x DOS tables. --dos and
        --band-surf select derived plots and are only meaningful for QE outputs
        with band energies: combine `--bands --dos` for a linked band+DOS view.
        --band-surf plots a 2D k-grid (slab): QE symmetry-reduced meshes are
        expanded to the full grid from the printed symmetry matrices (the fs.x
        method), and a 2D .bxsf produced by fs.x is sliced directly. It conflicts
        with --bands.
        Structure conversion formats are chosen by the --convert output extension:
          .xsf .cif .poscar/.contcar/.vasp .xyz .pwi/.in/.inp/.qe
        Batch --convert-all requires --format <xsf|cif|poscar|xyz|qe|struct|d12>; with a single-file
        --convert the output format comes from the output extension, so --format is
        accepted only when it names that same format.
        Animation --export-anim takes optional --fps N (default 10), --anim-size WxH
        (default 640x480), --frame N (0-based STARTING frame, default 0) and
        --frames K (export at most K frames from the start frame; default: all remaining).
        Only one of --export, --convert, --convert-all, --export-anim, --script may be used at once.
        """)
    }
}
