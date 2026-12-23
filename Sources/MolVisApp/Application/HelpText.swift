import Foundation

/// The text of `--help`. Formats and limits come from the values the parser itself uses.
enum HelpText {
    static var text: String {
        [introduction, reading, plots, images, conversion, animations, formats].joined(separator: "\n\n")
    }

    private static let introduction = """
        mcrysden v\(App.appVersion): crystal and molecule viewer for macOS

        Usage:
          mcrysden                                 Reopen the last file in a window
          mcrysden FILE [STATE.mvis-state]         Open a file, with a saved state if given
          mcrysden FILE --export IMAGE             Write an image
          mcrysden FILE --convert OUTPUT           Convert to another structure format
          mcrysden FOLDER --convert-all FOLDER --format FORMAT
                                                   Convert every file in a folder
          mcrysden FILE --export-anim MOVIE        Write an animation
          mcrysden --script SCRIPT                 Run a script
          mcrysden --help                          Show this text (also -h)
          mcrysden --version                       Show the version

        The export, conversion and script options open no window, and only one of them can be
        used at a time. They exit with 0 on success; otherwise they print the reason to
        standard error and exit with 1.
        """

    private static let reading = section("Reading the file:", [
        ("--frame N", "Use animation frame N, counted from 0. With --export-anim: start there."),
        ("--kpath FILE", """
            Import a k-path from a QE K_POINTS, VASP KPOINTS, Wannier90 kpoint_path
            or XCrySDen .kpf file.
            """),
        ("--", "Everything after this is a file name, even if it starts with a dash.")
    ])

    private static let plots = section("Plots, for a QE output with band energies:", [
        ("--bands", """
            Plot the bands. Energies on a k-point mesh are interpolated along the
            k-path: the one from --kpath, else a default path.
            """),
        ("--dos", """
            Compute the total density of states from a uniform k-point mesh.
            Together with --bands: show both plots side by side.
            """),
        ("--band-surf", """
            Show band surfaces near the Fermi level for a two-dimensional k-point
            grid. A symmetry-reduced mesh is expanded to the full grid if the
            output lists the symmetry matrices. Also reads a two-dimensional
            .bxsf file from fs.x. Not together with --bands.
            """)
    ])

    private static let images = section("Images:", [
        ("--export PATH", """
            Write 800 x 800 pixels as .png, .pdf, .svg, .eps or .ps. In .pdf and
            .svg, lines and text are vectors over a picture of the atoms. Plots
            are vectors in .pdf only, and .eps and .ps contain a picture.
            """),
        ("--msaa 1|2|4|8", "Samples per pixel for smooth edges; 1 is off. Default: as saved."),
        ("--preset NAME", "Rendering quality: \(orList(PublicationPreset.allCases.map(\.rawValue))).")
    ])

    private static let conversion = section("Structure conversion:", [
        ("--convert PATH", """
            The extension selects the format: .xsf, .cif, .poscar .contcar .vasp,
            .xyz, .pwi .in .inp .qe, .struct, .d12 .crystal
            """),
        ("--convert-all FOLDER", "Convert the files of the input folder into FOLDER. Needs --format."),
        ("--format FORMAT", """
            \(orList(App.convertFormatFlags)).
            With --convert, it must agree with the extension.
            """),
        ("--pwi2xsf PATH", "Convert a QE input file to .xsf."),
        ("--pwo2xsf PATH", "Convert a QE output file to .xsf."),
        ("--struct2xsf PATH", "Convert a WIEN2k struct file to .xsf.")
    ])

    private static let animations = section("Animations:", [
        ("--export-anim PATH", """
            Write .gif, .apng or .mp4, with at most \(AnimationExporter.maxFrameCount) frames.
            """),
        ("--frames K", "Write at most K frames. Default: all from the start frame."),
        ("--fps N", "Frames per second, 1 to 600. Default: 10."),
        ("--anim-size WxH", """
            Size in pixels, at most \(AnimationExporter.maxDimension) per side and \
            \(AnimationExporter.maxTotalPixels / 1_000_000) million in total.
            Default: 640x480.
            """)
    ])

    private static let formats: String = {
        let rows = App.formatTable.map { info in
            (info.flag, info.name + ": " + info.extensions.map { "." + $0 }.joined(separator: " "))
        }
        return section("""
            Input formats. The file name selects the format, and for .out the content does. One of
            these options overrides it:
            """, rows) + "\n\nAll of them may be compressed (.gz). Lengths given in bohr are converted to angstrom."
    }()

    private static func orList(_ words: [String]) -> String {
        guard let last = words.last, words.count > 1 else { return words.first ?? "" }
        return words.dropLast().joined(separator: ", ") + " or " + last
    }

    /// A heading and one row per option, with the descriptions aligned in a second column.
    private static func section(_ heading: String, _ rows: [(option: String, text: String)]) -> String {
        let column = 24
        let lines = rows.map { row -> String in
            let option = row.option.padding(toLength: column, withPad: " ", startingAt: 0)
            let indent = "\n" + String(repeating: " ", count: column + 2)
            return "  " + option + row.text.replacingOccurrences(of: "\n", with: indent)
        }
        return ([heading] + lines).joined(separator: "\n")
    }
}
