import AppKit

/// The commands of the app itself. Those of a viewer are in `MainWindowController+Commands.swift`.
extension App: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(openDocument(_:)), #selector(openRecentFile(_:)), #selector(showCommandPalette(_:)):
            // An open panel or a message on the window has to be answered first.
            return activeViewer?.window.attachedSheet == nil
        case #selector(clearRecentFiles(_:)):
            return !RecentFiles.urls.isEmpty
        default:
            return true
        }
    }

    // MARK: File

    @objc func newDocument(_ sender: Any?) {
        MainActor.assumeIsolated { _ = makeViewerWindow() }
    }

    @MainActor
    @objc func openDocument(_ sender: Any?) {
        let viewer = activeViewer
        OpenPanel.show(on: viewer?.window) { [weak self] urls, format in
            guard let self else { return }
            (viewer ?? self.makeViewerWindow()).open(urls, as: format)
        }
    }

    @MainActor
    @objc func openRecentFile(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        (activeViewer ?? makeViewerWindow()).open(url)
    }

    @objc func clearRecentFiles(_ sender: Any?) { RecentFiles.clear() }

    // MARK: View

    @MainActor
    @objc func showCommandPalette(_ sender: Any?) { CommandPalette.show() }

    // MARK: Help

    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "mcrysden",
            .applicationVersion: Self.appVersion,
            // The build number, which this app does not have.
            .version: "",
            .credits: Self.credits
        ])
    }

    static var credits: NSAttributedString {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: centered
        ]
        let text = NSMutableAttributedString(string: """
            A viewer for crystal and molecular structures.

            Modelled on XCrySDen by Anton Kokalj, the original program for crystalline \
            structures and densities.

            """, attributes: attributes)
        var link = attributes
        link[.link] = URL(string: "http://www.xcrysden.org/")
        text.append(NSAttributedString(string: "www.xcrysden.org", attributes: link))
        return text
    }

    @MainActor
    @objc func showHelpTopic(_ sender: NSMenuItem) {
        HelpWindow.shared.show(HelpTopic(rawValue: sender.tag) ?? .controls)
    }

    @objc func openReadMe(_ sender: Any?) {
        if let readMe = Self.readMe { NSWorkspace.shared.open(readMe) }
    }

    /// The project's description, if the app runs from the folder it was built in, which is up to
    /// four levels above `.build/arm64-apple-macosx/release/mcrysden`.
    static let readMe: URL? = {
        var folder = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<4 {
            guard let candidate = folder else { return nil }
            let package = candidate.appendingPathComponent("Package.swift").path
            let readMe = candidate.appendingPathComponent("README.md")
            if FileManager.default.fileExists(atPath: package) {
                return FileManager.default.fileExists(atPath: readMe.path) ? readMe : nil
            }
            folder = candidate.deletingLastPathComponent()
        }
        return nil
    }()
}

/// Fills File > Open Recent when it opens.
extension App: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let urls = RecentFiles.urls
        for (url, name) in zip(urls, RecentFiles.names(of: urls)) {
            let item = menu.addItem(withTitle: name, action: #selector(openRecentFile(_:)), keyEquivalent: "")
            item.representedObject = url
            item.toolTip = url.path
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        menu.addItem(withTitle: "Clear Menu", action: #selector(clearRecentFiles(_:)), keyEquivalent: "")
    }
}
