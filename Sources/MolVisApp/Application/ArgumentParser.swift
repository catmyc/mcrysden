import Foundation

/// Turns the command line into `LaunchOptions`.
///
/// An option that would have no effect is refused rather than ignored, so the checks after
/// reading matter as much as the reading itself. `HelpText` describes the same grammar.
struct ArgumentParser {
    private typealias CLIError = App.CLIError

    private let arguments: [String]
    private var index = 0
    private var options = App.LaunchOptions()
    private var positionals: [String] = []
    private var forcedFormat: ParseFormat?
    private var convertRequiresXSF = false
    /// Options that take a value and were already given.
    private var given: Set<String> = []

    static func parse(_ arguments: [String]) throws -> App.LaunchOptions {
        var parser = ArgumentParser(arguments: arguments)
        try parser.readArguments()
        try parser.assignPositionals()
        try parser.checkExport()
        try parser.checkKPath()
        try parser.checkSingleAction()
        try parser.checkConversion()
        try parser.checkBatchConversion()
        try parser.checkAnimation()
        try parser.checkPlots()
        return parser.options
    }

    private init(arguments: [String]) { self.arguments = arguments }

    // MARK: - Reading

    private mutating func readArguments() throws {
        var optionsEnded = false
        while index < arguments.count {
            let argument = arguments[index]
            index += 1
            if optionsEnded {
                positionals.append(argument)
            } else if argument == "--" {
                optionsEnded = true
            } else if try !readAction(argument), try !readSetting(argument), try !readFormat(argument) {
                guard !argument.hasPrefix("-") else { throw CLIError.invalid("unknown option: \(argument)") }
                positionals.append(argument)
            }
        }
    }

    /// Options that select what to do without a window.
    private mutating func readAction(_ flag: String) throws -> Bool {
        switch flag {
        case "--export":
            options.exportURL = try path(flag, "--export requires exactly one output path")
        case "--convert":
            options.convertURL = try path("--convert", "--convert requires exactly one output path")
        case "--pwi2xsf":
            try readXSFConversion(flag, from: .pwi)
        case "--pwo2xsf":
            try readXSFConversion(flag, from: .pwo)
        case "--struct2xsf":
            try readXSFConversion(flag, from: .struct_)
        case "--convert-all":
            options.convertAllURL = try path(flag, "--convert-all requires exactly one output directory")
        case "--script":
            options.scriptURL = try path(flag, "--script requires exactly one file path")
        case "--export-anim":
            options.exportAnimationURL = try path(flag, "--export-anim requires exactly one output path")
        default:
            return false
        }
        return true
    }

    /// `--pwi2xsf` and its siblings are `--convert` with the input format fixed.
    private mutating func readXSFConversion(_ flag: String, from format: ParseFormat) throws {
        options.convertURL = try path("--convert", "\(flag) requires exactly one .xsf output path")
        convertRequiresXSF = true
        try force(format)
    }

    /// Options that change how a file is read, shown or written.
    private mutating func readSetting(_ flag: String) throws -> Bool {
        switch flag {
        case "--kpath":
            options.kPathImportURL = try path(flag, "--kpath requires exactly one file path")
        case "--format":
            let names = App.convertFormatFlags.joined(separator: ", ")
            options.convertFormat = try value(flag, "--format requires one of: " + names, App.parseConvertFormat)
        case "--fps":
            options.animFPS = try integer(flag, in: 1...600, "--fps requires an integer in 1...600")
        case "--frames":
            options.animFrameCount = try integer(flag, in: 0...Int(Int32.max),
                                                 "--frames requires a non-negative 32-bit integer")
        case "--anim-size":
            options.animSize = try value(flag, "--anim-size requires WxH (e.g. 640x480)", App.parseAnimSize)
        case "--frame":
            options.frame = try integer(flag, in: 0...Int(Int32.max),
                                        "--frame requires one non-negative 32-bit integer")
        case "--msaa":
            options.msaaSampleCount = try value(flag, "--msaa requires a value of 1, 2, 4, or 8") { text in
                Int(text).flatMap { [1, 2, 4, 8].contains($0) ? $0 : nil }
            }
        case "--preset":
            let names = PublicationPreset.allCases.map(\.rawValue).joined(separator: ", ")
            options.preset = try value(flag, "--preset requires one of: " + names) { PublicationPreset(rawValue: $0) }
        case "--band-surf":
            guard !options.bandSurf else { throw CLIError.invalid("--band-surf may be given only once") }
            options.bandSurf = true
        case "--dos":
            guard !options.dosPlot else { throw CLIError.invalid("--dos may be given only once") }
            options.dosPlot = true
        default:
            return false
        }
        return true
    }

    private mutating func readFormat(_ flag: String) throws -> Bool {
        guard let info = App.formatTable.first(where: { $0.flag == flag }) else { return false }
        try force(info.format)
        // `--bands` names a file format and asks for the plot of its bands.
        if info.format == .bands { options.bandPlot = true }
        return true
    }

    private mutating func force(_ format: ParseFormat) throws {
        guard forcedFormat == nil else { throw CLIError.invalid("multiple force-format flags are not allowed") }
        forcedFormat = format
    }

    // MARK: - Values

    /// The argument after `flag`, converted. `message` covers a missing, repeated or bad value.
    /// Another option is never taken as a value.
    private mutating func value<Value>(_ flag: String, _ message: String,
                                       _ convert: (String) -> Value?) throws -> Value {
        guard given.insert(flag).inserted, index < arguments.count,
              !arguments[index].hasPrefix("--"), let value = convert(arguments[index]) else {
            throw CLIError.invalid(message)
        }
        index += 1
        return value
    }

    private mutating func path(_ flag: String, _ message: String) throws -> URL {
        try value(flag, message) { URL(fileURLWithPath: $0) }
    }

    private mutating func integer(_ flag: String, in range: ClosedRange<Int>, _ message: String) throws -> Int {
        try value(flag, message) { text in Int(text).flatMap { range.contains($0) ? $0 : nil } }
    }

    // MARK: - Checks

    private mutating func assignPositionals() throws {
        guard positionals.count <= 2 else { throw CLIError.invalid("too many positional arguments") }
        if let first = positionals.first { options.inputURL = URL(fileURLWithPath: first) }
        if options.frame != -1 { try requireInput("--frame requires an input file") }
        if forcedFormat != nil { try requireInput("force-format flags require an input file") }
        let isState = positionals.last?.lowercased().hasSuffix(".mvis-state") == true
        if positionals.count == 1, isState {
            throw CLIError.invalid("a state file requires an input file")
        }
        if positionals.count == 2 {
            guard isState else {
                throw CLIError.invalid("second positional argument must be a .mvis-state file")
            }
            options.stateURL = URL(fileURLWithPath: positionals[1])
        }
        options.format = forcedFormat
    }

    private func requireInput(_ message: String) throws {
        guard options.inputURL != nil else { throw CLIError.invalid(message) }
    }

    /// Refuses a path that is also the input or the state file. `description` starts the message.
    private func requireDistinct(_ url: URL, _ description: String) throws {
        for protected in [options.inputURL, options.stateURL].compactMap({ $0 }) where App.sameFile(url, protected) {
            throw CLIError.invalid("\(description): \(protected.path)")
        }
    }

    private func checkExport() throws {
        guard let output = options.exportURL else { return }
        try requireInput("--export requires an input file")
        guard App.supportedExportExtensions.contains(output.pathExtension.lowercased()) else {
            throw CLIError.invalid("unsupported export extension: \(output.pathExtension)")
        }
    }

    private func checkKPath() throws {
        guard let route = options.kPathImportURL else { return }
        try requireInput("a structure file is required to import a k-path")
        try requireDistinct(route, "--kpath file aliases the input or state file")
    }

    private func checkSingleAction() throws {
        let actions = [options.exportURL, options.convertURL, options.convertAllURL,
                       options.scriptURL, options.exportAnimationURL]
        guard actions.compactMap({ $0 }).count <= 1 else {
            throw CLIError.invalid("only one of --export, --convert, --convert-all, --script, --export-anim may be used at once")
        }
    }

    private func checkConversion() throws {
        guard let output = options.convertURL else { return }
        try requireInput("--convert requires an input file")
        if let requested = options.convertFormat { try checkFormat(requested, matches: output) }
        if convertRequiresXSF, output.pathExtension.lowercased() != "xsf" {
            throw CLIError.invalid("--pwi2xsf/--pwo2xsf/--struct2xsf require an .xsf output path")
        }
        try requireDistinct(output, "--convert output aliases the input or state file")
    }

    /// The output extension already selects the format of `--convert`, so `--format` may only
    /// repeat it: `--convert out.cif --format xsf` names two different targets.
    private func checkFormat(_ requested: StructureExportFormat, matches output: URL) throws {
        guard let actual = Converter.outputFormat(forExtension: output.pathExtension) else {
            throw CLIError.invalid("unsupported --convert output extension: \(output.pathExtension)")
        }
        guard actual == requested else {
            throw CLIError.invalid("--format \(App.convertFormatName(requested)) conflicts with the --convert output "
                                   + "extension .\(output.pathExtension.lowercased()) "
                                   + "(\(App.convertFormatName(actual))); --format selects the output format "
                                   + "for --convert-all only")
        }
    }

    private func checkBatchConversion() throws {
        guard let output = options.convertAllURL else { return }
        try requireInput("--convert-all requires an input directory as the positional argument")
        guard options.convertFormat != nil else {
            let names = App.convertFormatFlags.joined(separator: "|")
            throw CLIError.invalid("--convert-all requires --format <\(names)>")
        }
        try requireDistinct(output, "--convert-all output directory aliases the input")
    }

    private func checkAnimation() throws {
        if let output = options.exportAnimationURL {
            try requireInput("--export-anim requires an input file")
            guard ["gif", "apng", "mp4"].contains(output.pathExtension.lowercased()) else {
                throw CLIError.invalid("--export-anim requires a .gif, .apng, or .mp4 output path")
            }
        } else if let flag = ["--frames", "--fps", "--anim-size"].first(where: given.contains) {
            throw CLIError.invalid("\(flag) requires --export-anim")
        }
        if options.convertFormat != nil, options.convertURL == nil, options.convertAllURL == nil {
            throw CLIError.invalid("--format requires --convert or --convert-all")
        }
    }

    private func checkPlots() throws {
        if options.bandSurf && options.bandPlot {
            throw CLIError.invalid("--band-surf cannot be combined with --bands; they select different plots")
        }
        if options.electronicFlags.isAny {
            try requireInput("--bands/--dos/--band-surf require an input file")
        }
    }
}
