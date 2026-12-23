import SwiftUI

/// Fills the viewport while no file is open.
struct WelcomeView: View {
    let model: ShellModel
    let recentFiles: [URL]
    let chooseFile: () -> Void
    let open: (URL) -> Void

    var body: some View {
        Group {
            if let file = model.openingFile {
                ProgressView("Opening \(file)…")
            } else {
                content
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var content: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.tint)
                Text("Open a structure").font(.title2.weight(.semibold))
                Text("Crystals, molecules, animations, volumetric data and band structures from Quantum ESPRESSO, CRYSTAL, WIEN2k, VASP, ORCA, FHI-aims and Gaussian, and XSF, CIF, PDB and XYZ files.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 380)
            }
            VStack(spacing: 8) {
                Button("Open…", action: chooseFile)
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                Text("or drop a file anywhere in this window").font(.callout).foregroundStyle(.secondary)
            }
            if !recentFiles.isEmpty { recentList }
        }
    }

    private var recentList: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Recent files").font(.headline).padding(.leading, 8).padding(.bottom, 4)
            ForEach(recentFiles.prefix(4), id: \.self) { url in
                RecentFileRow(url: url) { open(url) }
            }
        }
        .frame(maxWidth: 380)
    }
}

private struct RecentFileRow: View {
    let url: URL
    let open: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "doc").foregroundStyle(.secondary)
                Text(url.lastPathComponent).truncationMode(.middle).layoutPriority(1)
                Spacer(minLength: 8)
                Text(folder).font(.callout).foregroundStyle(.secondary).truncationMode(.head)
            }
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
            .background(.quaternary.opacity(isHovered ? 1 : 0), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(url.path)
    }

    private var folder: String {
        (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }
}

/// Covers the viewport while a file that the app can open is dragged over the window.
struct DropTarget: View {
    let title: String

    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(Color.accentColor.opacity(0.12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 3) }
            .overlay {
                Label(title, systemImage: "arrow.down.doc")
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .floatingPanel()
            }
            .padding(8)
    }
}
