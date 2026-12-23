import AppKit

/// A command of the menu bar, as the palette lists it.
struct PaletteCommand {
    let title: String
    /// The menus that lead to the command, such as "View › Style".
    let path: String
    let shortcut: String
    let isEnabled: Bool
    let isOn: Bool
    let item: NSMenuItem

    /// Lists the commands of `menu` and its submenus with their current state. The viewer that they
    /// act on has to be in the key window, because it decides which of them are enabled.
    static func all(in menu: NSMenu, path: [String] = []) -> [PaletteCommand] {
        guard menu !== NSApplication.shared.servicesMenu else { return [] }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        return menu.items.flatMap { item -> [PaletteCommand] in
            if item.isSeparatorItem || item.isHidden { return [] }
            if let submenu = item.submenu { return all(in: submenu, path: path + [item.title]) }
            guard item.action != nil else { return [] }
            return [PaletteCommand(title: item.title, path: path.joined(separator: " › "),
                                   shortcut: shortcut(of: item), isEnabled: item.isEnabled,
                                   isOn: item.state == .on, item: item)]
        }
    }

    /// The best matches first; without a query, everything in the order of the menus. Commands
    /// that are not available now come last.
    static func matches(_ query: String, in commands: [PaletteCommand]) -> [PaletteCommand] {
        let scored = commands.enumerated().compactMap { index, command -> (index: Int, score: Int, command: PaletteCommand)? in
            // The title counts more than the menu names, which only help to tell commands apart.
            let title = FuzzySearch.score(query, in: command.title).map { $0 + 400 }
            guard let score = title ?? FuzzySearch.score(query, in: "\(command.path) \(command.title)") else { return nil }
            return (index, score, command)
        }
        return scored.sorted { lhs, rhs in
            if lhs.command.isEnabled != rhs.command.isEnabled { return lhs.command.isEnabled }
            return lhs.score == rhs.score ? lhs.index < rhs.index : lhs.score > rhs.score
        }.map(\.command)
    }

    /// Writes a shortcut the way menus do, such as "⇧⌘E".
    static func shortcut(of item: NSMenuItem) -> String {
        guard !item.keyEquivalent.isEmpty else { return "" }
        let modifiers = item.keyEquivalentModifierMask
        let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let prefix = symbols.filter { modifiers.contains($0.0) }.map(\.1).joined()
        return prefix + (item.keyEquivalent == "\r" ? "↩" : item.keyEquivalent.uppercased())
    }
}
