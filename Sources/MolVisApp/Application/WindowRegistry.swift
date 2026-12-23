import AppKit

/// The open viewer windows. Menu actions go to the active one, which is tracked here because
/// NSApp may have no key window, for example while an export panel is in front.
final class WindowRegistry {
    private(set) var controllers: [MainWindowController] = []
    private weak var lastActive: MainWindowController?

    var active: MainWindowController? { lastActive ?? controllers.last }

    func add(_ controller: MainWindowController) {
        guard !controllers.contains(where: { $0 === controller }) else { return }
        controllers.append(controller)
        lastActive = controller
    }

    func remove(_ controller: MainWindowController) {
        controllers.removeAll { $0 === controller }
        if lastActive === controller { lastActive = nil }
    }

    func makeActive(_ controller: MainWindowController) {
        if controllers.contains(where: { $0 === controller }) { lastActive = controller }
    }
}
