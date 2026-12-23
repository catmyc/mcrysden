import Foundation
import Observation

/// What the bars and overlays around the viewport show. The controller fills it, the views read it.
@Observable
final class ShellModel {
    var status = StatusLine(StatusLine.Situation(isEmpty: true))
    /// The name of the file that is being read.
    var openingFile: String?
    var readout: SelectionReadout?
    private(set) var notices: [Notice] = []

    /// Why the structure is shown without bonds. A notice says so once, until the reason changes.
    var bondProblem: String? {
        didSet {
            guard bondProblem != oldValue else { return }
            dismissNotice(on: .bonds)
            guard let bondProblem else { return }
            show(Notice(subject: .bonds, symbol: "exclamationmark.triangle.fill", text: bondProblem))
        }
    }

    /// Shows a notice in place of an earlier one on the same subject.
    func show(_ notice: Notice) {
        notices.removeAll { $0.subject == notice.subject }
        notices.append(notice)
        guard let lifetime = notice.lifetime else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime) { [weak self] in
            self?.notices.removeAll { $0.id == notice.id }
        }
    }

    func dismissNotice(on subject: Notice.Subject) {
        notices.removeAll { $0.subject == subject }
    }
}

/// A message over the viewport that does not interrupt the user.
struct Notice: Identifiable {
    enum Subject { case fileChange, file, bonds, refusal, copy, success, failure }

    let id = UUID()
    var subject: Subject
    var symbol: String
    var text: String
    /// A button in the notice; pressing it also closes the notice.
    var action: (title: String, run: () -> Void)?
    /// Seconds until the notice goes by itself; nil if it stays until it is closed.
    var lifetime: TimeInterval?

    static func refusal(_ reason: String) -> Notice {
        Notice(subject: .refusal, symbol: "exclamationmark.triangle.fill", text: reason, lifetime: 8)
    }
}
