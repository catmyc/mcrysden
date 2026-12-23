import AppKit
import SwiftUI

enum HelpTopic: Int, CaseIterable, Identifiable {
    case controls, files, commandLine

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .controls: return "Keyboard and Mouse"
        case .files: return "Supported Files"
        case .commandLine: return "Command Line"
        }
    }
}

/// The help window. There is one at most, and a menu item switches it to its topic.
final class HelpWindow {
    static let shared = HelpWindow()

    @Observable
    final class Selection {
        var topic = HelpTopic.controls
        var controls: [HelpContent.Section] = []
    }

    private let selection = Selection()
    private lazy var window: NSWindow = {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "mcrysden Help"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 520, height: 320)
        window.contentView = NSHostingView(rootView: HelpView(selection: selection))
        window.center()
        return window
    }()

    func show(_ topic: HelpTopic) {
        selection.topic = topic
        selection.controls = HelpContent.controls(in: NSApp.mainMenu)
        window.makeKeyAndOrderFront(nil)
    }
}

struct HelpView: View {
    @Bindable var selection: HelpWindow.Selection

    var body: some View {
        VStack(spacing: 0) {
            Picker("Topic", selection: $selection.topic) {
                ForEach(HelpTopic.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(12)
            Divider()
            ScrollView {
                content.frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private var content: some View {
        switch selection.topic {
        case .controls: HelpTable(sections: selection.controls)
        case .files: HelpTable(sections: HelpContent.files)
        case .commandLine: Text(HelpText.text).font(.system(size: 11, design: .monospaced)).fixedSize()
        }
    }
}

/// Rows of an input and what it does, under headings.
private struct HelpTable: View {
    let sections: [HelpContent.Section]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(sections, id: \.title) { section in
                VStack(alignment: .leading, spacing: 6) {
                    Text(section.title).font(.headline)
                    Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 5) {
                        ForEach(Array(section.rows.enumerated()), id: \.offset) { _, row in
                            GridRow {
                                Text(row.input).frame(width: 180, alignment: .leading)
                                Text(row.effect).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }
}
