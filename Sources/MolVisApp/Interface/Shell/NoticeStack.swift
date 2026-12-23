import SwiftUI

/// Messages over the viewport, newest last.
struct NoticeStack: View {
    let model: ShellModel

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            ForEach(model.notices) { notice in
                NoticeRow(notice: notice) { model.dismissNotice(on: notice.subject) }
                    .padding(.bottom, 8)
            }
        }
    }
}

private struct NoticeRow: View {
    let notice: Notice
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: notice.symbol)
                .foregroundStyle(notice.subject == .copy ? Color.secondary : Color.orange)
            Text(notice.text).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let action = notice.action {
                Button(action.title) {
                    dismiss()
                    action.run()
                }
                .controlSize(.small)
            }
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .help("Close this message")
                .accessibilityLabel("Close this message")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: 420)
        .fixedSize(horizontal: true, vertical: false)
        .floatingPanel()
        .accessibilityElement(children: .contain)
    }
}
