import Foundation

/// What one invocation asks for. It is decided before AppKit finishes launching, because only a
/// request for a window may turn the process into a visible app.
enum LaunchRequest {
    case help
    case version
    case invalid(Error)
    case headless(HeadlessAction, App.LaunchOptions)
    case window(App.LaunchOptions)

    init(arguments: [String]) {
        if let question = Self.question(in: arguments) {
            self = question
            return
        }
        do {
            let options = try App.parseArguments(arguments)
            if let action = options.headlessAction {
                self = .headless(action, options)
            } else {
                self = .window(options)
            }
        } catch {
            self = .invalid(error)
        }
    }

    /// Asking for help or the version wins over every mistake elsewhere on the command line.
    private static func question(in arguments: [String]) -> LaunchRequest? {
        let options = arguments.prefix { $0 != "--" }
        if options.contains("--help") || options.contains("-h") { return .help }
        return options.contains("--version") ? .version : nil
    }

    var opensWindow: Bool {
        if case .window = self { return true }
        return false
    }
}

/// Work that one invocation does without a window.
enum HeadlessAction {
    case export(input: URL, output: URL)
    case convert(input: URL, output: URL)
    case convertAll(input: URL, output: URL)
    case exportAnimation(input: URL, output: URL)
    case script(URL)

    /// The name used in a failure message.
    var name: String {
        switch self {
        case .export: return "export"
        case .convert: return "convert"
        case .convertAll: return "convert-all"
        case .exportAnimation: return "export-anim"
        case .script: return "script"
        }
    }
}

extension App.LaunchOptions {
    /// The action these options select, or nil to open a window. The parser allows one at most.
    var headlessAction: HeadlessAction? {
        if let scriptURL { return .script(scriptURL) }
        guard let inputURL else { return nil }
        if let exportURL { return .export(input: inputURL, output: exportURL) }
        if let convertURL { return .convert(input: inputURL, output: convertURL) }
        if let convertAllURL { return .convertAll(input: inputURL, output: convertAllURL) }
        if let exportAnimationURL { return .exportAnimation(input: inputURL, output: exportAnimationURL) }
        return nil
    }
}

/// Messages for the terminal. Results go to standard output, where a script can use them;
/// everything else goes to standard error.
enum Console {
    static func result(_ message: String) { print("[mcrysden] \(message)") }
    static func error(_ message: String) { fputs("[mcrysden] \(message)\n", stderr) }
}
