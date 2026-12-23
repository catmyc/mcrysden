import AppKit

/// A search field over all commands. Type a few letters, choose with the arrow keys, run the
/// command with Return, or leave with Esc.
final class CommandPalette: NSObject, NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// The open palette. Nothing else keeps it.
    private static var current: CommandPalette?

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private let commands: [PaletteCommand]
    private var shown: [PaletteCommand]
    /// The window to return to, because the command acts on the key window.
    private weak var origin: NSWindow?
    let panel: NSPanel
    let field = NSTextField()
    private let table = NSTableView()

    static func show() {
        guard current == nil, let bar = NSApp.mainMenu, let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let commands = PaletteCommand.all(in: bar).filter { $0.item.action != #selector(App.showCommandPalette(_:)) }
        // Hide, Quit and the like are the same in every app, so they come last.
        let general = bar.items.first?.title
        let ordered = commands.filter { $0.path != general } + commands.filter { $0.path == general }
        let palette = CommandPalette(commands: ordered, origin: window)
        current = palette
        palette.place(over: window)
        palette.panel.makeKeyAndOrderFront(nil)
        palette.panel.makeFirstResponder(palette.field)
    }

    init(commands: [PaletteCommand], origin: NSWindow?) {
        self.commands = commands
        shown = PaletteCommand.matches("", in: commands)
        self.origin = origin
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 380),
                      styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.level = .modalPanel
        panel.delegate = self
        panel.contentView = makeContent()
        selectRow(0)
    }

    private func place(over window: NSWindow) {
        let size = panel.frame.size
        let top = window.frame.maxY - window.frame.height * 0.15
        panel.setFrameOrigin(NSPoint(x: window.frame.midX - size.width / 2, y: top - size.height))
    }

    /// The command that Return runs.
    var selected: PaletteCommand? { shown.indices.contains(table.selectedRow) ? shown[table.selectedRow] : nil }

    // MARK: - Content

    private func makeContent() -> NSView {
        field.placeholderString = "Search commands"
        field.font = .systemFont(ofSize: 18)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.setAccessibilityLabel("Search commands")

        table.addTableColumn(NSTableColumn(identifier: .init("command")))
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 26
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(runSelected)
        table.refusesFirstResponder = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        let line = NSBox()
        line.boxType = .separator
        let background = NSVisualEffectView()
        background.material = .menu
        background.state = .active
        for view in [field, line, scroll] {
            view.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(view)
            let inset: CGFloat = view === field ? 18 : 0
            view.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: inset).isActive = true
            view.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -inset).isActive = true
        }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: background.topAnchor, constant: 16),
            line.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: background.bottomAnchor)
        ])
        return background
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let command = shown[row]
        let title = NSMutableAttributedString(string: command.isOn ? "✓ " + command.title : command.title, attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: command.isEnabled ? NSColor.labelColor : NSColor.disabledControlTextColor
        ])
        title.append(NSAttributedString(string: "   " + command.path, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: command.isEnabled ? NSColor.secondaryLabelColor : NSColor.disabledControlTextColor
        ]))
        let name = NSTextField(labelWithAttributedString: title)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let shortcut = NSTextField(labelWithString: command.shortcut)
        shortcut.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [name, NSView(), shortcut])
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        return stack
    }

    // MARK: - Keyboard

    func controlTextDidChange(_ notification: Notification) {
        shown = PaletteCommand.matches(field.stringValue, in: commands)
        table.reloadData()
        selectRow(0)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): selectRow(table.selectedRow - 1)
        case #selector(NSResponder.moveDown(_:)): selectRow(table.selectedRow + 1)
        case #selector(NSResponder.scrollPageUp(_:)): selectRow(table.selectedRow - 10)
        case #selector(NSResponder.scrollPageDown(_:)): selectRow(table.selectedRow + 10)
        case #selector(NSResponder.insertNewline(_:)): runSelected()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    private func selectRow(_ row: Int) {
        guard !shown.isEmpty else { return }
        let row = min(max(0, row), shown.count - 1)
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    // MARK: - Running

    @objc private func runSelected() {
        guard let command = selected, command.isEnabled, let action = command.item.action else { return NSSound.beep() }
        let origin = origin
        close()
        origin?.makeKey()
        NSApp.sendAction(action, to: command.item.target, from: command.item)
    }

    /// Clicking anywhere else closes the palette, like a menu.
    func windowDidResignKey(_ notification: Notification) { close() }

    private func close() {
        panel.delegate = nil
        panel.orderOut(nil)
        Self.current = nil
    }
}
