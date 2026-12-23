import AppKit

/// What the help window lists. Shortcuts and formats come from the menu bar and the parser, so
/// they cannot disagree with them.
enum HelpContent {
    struct Section {
        let title: String
        let rows: [Row]
    }

    struct Row {
        let input: String
        let effect: String
    }

    static func controls(in bar: NSMenu?) -> [Section] {
        [mouse, keys] + shortcuts(in: bar)
    }

    private static let mouse = Section(title: "Mouse and trackpad", rows: [
        Row(input: "Drag", effect: "Rotate the structure"),
        Row(input: "Option-drag or Shift-drag", effect: "Move the structure"),
        Row(input: "Scroll or pinch", effect: "Zoom in on what is under the pointer"),
        Row(input: "Turn two fingers", effect: "Turn the picture"),
        Row(input: "Double-click an atom", effect: "Bring it to the middle of the view"),
        Row(input: "Double-click elsewhere", effect: "Show the whole structure"),
        Row(input: "Click an atom", effect: "Select it, or pick it for a measurement; click again to deselect"),
        Row(input: "Right-drag", effect: "Move the structure or, if there is a slab, its lower plane"),
        Row(input: "Drop a file", effect: "Open it")
    ])

    private static let keys = Section(title: "Keys", rows: [
        Row(input: "Space", effect: "Play or pause the animation"),
        Row(input: "Arrows", effect: "Rotate the structure; with Option, move it; with Shift, turn the picture"),
        Row(input: "+ −", effect: "Zoom in or out"),
        Row(input: "← →", effect: "In an animation: previous or next frame"),
        Row(input: "Home, End", effect: "First or last frame"),
        Row(input: "Esc", effect: "Clear the selection, then stop measuring"),
        Row(input: "Arrows, Return, Esc", effect: "While editing a k-path: choose a point, add it, let go of it")
    ])

    /// One section for each menu, with the commands that have a shortcut.
    private static func shortcuts(in bar: NSMenu?) -> [Section] {
        guard let bar else { return [] }
        return bar.items.compactMap { item in
            guard let menu = item.submenu else { return nil }
            let rows = PaletteCommand.all(in: menu, path: [menu.title])
                .filter { !$0.shortcut.isEmpty }
                .map { Row(input: $0.shortcut, effect: $0.title) }
            return rows.isEmpty ? nil : Section(title: "\(menu.title) menu", rows: rows)
        }
    }

    static let files = [
        Section(title: "Structures, volumes, bands and densities of states", rows: App.formatTable.map { info in
            Row(input: info.extensions.map { "." + $0 }.joined(separator: " "), effect: info.name)
        }),
        Section(title: "Files of this app", rows: [
            Row(input: "." + SavedFormat.state.rawValue, effect: "State: the view and its settings, with a reference to the structure file"),
            Row(input: "." + SavedFormat.project.rawValue, effect: "Project: the structure together with its settings"),
            Row(input: ".tcl", effect: "XCrySDen script: opens its structure, or changes the view of the open one")
        ])
    ]
}
