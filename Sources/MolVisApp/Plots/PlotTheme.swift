import AppKit

/// Colours and fonts of a plot. Each background has its own set, because an inverted set would lose
/// contrast. The series colours stay apart for colour-blind readers and on paper.
struct PlotTheme {
    /// Nil leaves the background out.
    var background: NSColor?
    /// The values themselves, titles and names.
    let ink: NSColor
    /// Tick labels and reference lines.
    let quietInk: NSColor
    let axis: NSColor
    let grid: NSColor
    /// The faces of a three-dimensional box.
    let panel: NSColor
    /// Colours of the series in their fixed order. Neighbours differ for colour-blind readers too.
    let series: [NSColor]
    /// Spin up and spin down.
    let spin: [NSColor]
    /// The Fermi level in the band surface plot, where the colour map has no red.
    let fermi: NSColor

    let tickFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    let nameFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    let titleFont = NSFont.systemFont(ofSize: 12, weight: .regular)

    static let light = PlotTheme(
        background: .white, ink: color(0x191919), quietInk: color(0x5C5C5C), axis: color(0x8C8C8C),
        grid: color(0xE4E4E4), panel: color(0xF6F6F6),
        series: [0x257DE0, 0xF47230, 0x00B894, 0xF2A600, 0xEE7FAC, 0x008A17, 0x6A4CE2, 0xEC4647].map(color),
        spin: [0x257DE0, 0xEC4647].map(color),
        fermi: color(0xD93A3B))

    static let dark = PlotTheme(
        background: color(0x1E1E1E), ink: color(0xEFEFEF), quietInk: color(0xABABAB), axis: color(0x757575),
        grid: color(0x383838), panel: color(0x262626),
        series: [0x338CED, 0xE76624, 0x00A888, 0xD28E05, 0xE24D8B, 0x0AAC23, 0x9887EF, 0xEB6263].map(color),
        spin: [0x338CED, 0xEB6263].map(color),
        fermi: color(0xF0716F))

    static func onScreen(_ appearance: NSAppearance) -> PlotTheme {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    /// The set that can be read on `background`.
    static func suited(to background: NSColor) -> PlotTheme {
        let rgb = background.usingColorSpace(.deviceRGB) ?? .white
        let luminance = 0.299 * rgb.redComponent + 0.587 * rgb.greenComponent + 0.114 * rgb.blueComponent
        var theme = luminance < 0.45 ? PlotTheme.dark : .light
        theme.background = background
        return theme
    }

    /// A tick label.
    func tick(_ text: String) -> PlotText { PlotText(text, font: tickFont, color: quietInk) }
    /// The title of an axis.
    func title(_ text: String) -> PlotText { PlotText(text, font: titleFont, color: ink) }
    /// The name of a point, a curve or a level.
    func name(_ text: String) -> PlotText { PlotText(text, font: nameFont, color: ink) }

    private static func color(_ hex: UInt32) -> NSColor {
        let red = CGFloat((hex >> 16) & 0xFF) / 255
        let green = CGFloat((hex >> 8) & 0xFF) / 255
        let blue = CGFloat(hex & 0xFF) / 255
        return NSColor(deviceRed: red, green: green, blue: blue, alpha: 1)
    }
}
