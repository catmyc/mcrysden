import XCTest
@testable import MolVisApp

/// What the command line asks for, decided before any window exists.
final class LaunchTests: XCTestCase {
    func testHelpNamesTheOptionsTheParserKnows() {
        let words = HelpText.text.split { !($0.isLowercase || $0.isNumber || $0 == "-") }.map(String.init)
        let mentioned = Set(words.filter { $0.hasPrefix("--") && $0.count > 2 })
        XCTAssertGreaterThan(mentioned.count, 30)
        for option in mentioned {
            XCTAssertFalse(failure([option]).hasPrefix("unknown option"), "--help lists \(option), which is refused")
        }
        let known = App.formatFlags.union([
            "--export", "--convert", "--pwi2xsf", "--pwo2xsf", "--struct2xsf", "--convert-all", "--script",
            "--export-anim", "--kpath", "--format", "--fps", "--frames", "--anim-size", "--frame", "--msaa",
            "--preset", "--bands", "--dos", "--band-surf"
        ])
        XCTAssertEqual(known.subtracting(mentioned), [], "options missing from --help")
    }

    func testRequestSeparatesHeadlessWorkFromWindows() {
        func request(_ arguments: String...) -> LaunchRequest { LaunchRequest(arguments: arguments) }

        guard case .help = request("--nope", "--help") else { return XCTFail("help must win over a mistake") }
        guard case .version = request("--version", "a.xyz") else { return XCTFail("not the version") }
        guard case .invalid = request("--nope") else { return XCTFail("a mistake must be reported") }
        guard case .headless(.export(let input, let output), let options) =
                request("a.xyz", "--frame", "2", "--export", "b.png") else { return XCTFail("not an export") }
        XCTAssertEqual([input.lastPathComponent, output.lastPathComponent], ["a.xyz", "b.png"])
        XCTAssertEqual(options.frame, 2)
        XCTAssertFalse(request("--script", "run.mvs").opensWindow)

        guard case .window(let file) = request("--", "--help") else { return XCTFail("not a file name") }
        XCTAssertEqual(file.inputURL?.lastPathComponent, "--help")
        XCTAssertTrue(request().opensWindow)
    }

    private func failure(_ arguments: [String]) -> String {
        if case .invalid(let error) = LaunchRequest(arguments: arguments) { return "\(error)" }
        return ""
    }
}
