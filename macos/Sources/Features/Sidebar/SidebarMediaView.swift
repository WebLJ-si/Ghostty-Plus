import QuickLookThumbnailing
import SwiftUI

/// The Media panel: images, videos and PDFs shown by terminal programs.
struct SidebarMediaView: View {
    let model: SidebarModel
    @ObservedObject private var store = MediaStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SidebarPanelHeader("Media") { EmptyView() }
            if store.items.isEmpty {
                Text("Nothing yet. Run ghostty-show file.png, or ⌘-click an image path.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(store.items, id: \.self) { url in
                            MediaRow(url: url, model: model)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                }
            }
        }
    }
}

private struct MediaRow: View {
    let url: URL
    let model: SidebarModel
    @State private var thumbnail: NSImage?

    private var name: String { url.lastPathComponent }

    var body: some View {
        HStack(spacing: 4) {
            Button { MediaStore.shared.preview(url) } label: {
                HStack(spacing: 8) {
                    Group {
                        if let thumbnail {
                            Image(nsImage: thumbnail).resizable().scaledToFit()
                        } else {
                            Image(systemName: "doc").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 48, height: 40)
                    .accessibilityHidden(true)
                    Text(name)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Quick Look")

            Menu { actions } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Actions")
                .accessibilityLabel("Actions for \(name)")
        }
        .padding(4)
        .contextMenu { actions }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .help(url.path)
        .task(id: url) {
            let request = QLThumbnailGenerator.Request(
                fileAt: url, size: CGSize(width: 48, height: 40),
                scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .all)
            thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage
        }
    }

    @ViewBuilder private var actions: some View {
        Button("Quick Look") { MediaStore.shared.preview(url) }
        Button("Save to Downloads") { MediaStore.shared.saveToDownloads(url) }
        // The system share menu, AirDrop included.
        ShareLink("Share…", item: url)
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Divider()
        Button("Remove from List") {
            MediaStore.shared.remove(url)
            model.focusTerminal()
        }
    }
}
