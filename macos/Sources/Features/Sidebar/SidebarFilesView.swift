import AppKit
import SwiftUI

/// "Files" panel: recent folders and a file explorer rooted at the current folder.
struct SidebarFilesView: View {
    @ObservedObject var model: SidebarModel
    @ObservedObject var store: SidebarStore
    @StateObject private var explorer = FileExplorer()
    @State private var recentExpanded = true
    @State private var showAllRecents = false
    /// Explorer row under the pointer, for the hover highlight.
    @State private var hoveredPath: String?

    private static let recentPreview = 4

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                recentSection
                explorerSection
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 8)
        }
        .onReceive(model.$pwd) { explorer.follow($0) }
    }

    // MARK: Recent

    @ViewBuilder
    private var recentSection: some View {
        Section {
            if recentExpanded {
                if store.recentFolders.isEmpty {
                    Text("No recent folders")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                } else {
                    let shown = showAllRecents
                        ? store.recentFolders
                        : Array(store.recentFolders.prefix(Self.recentPreview))
                    ForEach(shown, id: \.self) { recentRow($0) }
                    if store.recentFolders.count > Self.recentPreview {
                        Button(showAllRecents ? "Show fewer" : "Show all") {
                            showAllRecents.toggle()
                        }
                        .buttonStyle(.link)
                        .padding(.horizontal, 6)
                    }
                }
            }
        } header: {
            HStack {
                Button {
                    recentExpanded.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text("Recent")
                        Image(systemName: recentExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(recentExpanded ? "Collapse Recent" : "Expand Recent")
                Spacer()
                if !store.recentFolders.isEmpty {
                    Button("Clear") { store.clearRecents() }
                        .buttonStyle(.link)
                        .accessibilityLabel("Clear recent folders")
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
    }

    private func recentRow(_ folder: String) -> some View {
        Button {
            model.changeDirectory(to: folder)
        } label: {
            FolderLabel(path: folder)
                .modifier(SidebarRowStyle(selected: false, hovering: hoveredPath == "recent:" + folder))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hoveredPath = "recent:" + folder } else if hoveredPath == "recent:" + folder { hoveredPath = nil }
        }
        .contextMenu {
            Button("Open in New Tab") { model.newTab(folder: folder) }
            pinButton(folder)
        }
    }

    // MARK: Explorer

    @ViewBuilder
    private var explorerSection: some View {
        Section {
            ForEach(explorer.rows) { explorerRow($0) }
        } header: {
            explorerHeader
        }
    }

    private var explorerHeader: some View {
        let root = explorer.root
        let parent = URL(fileURLWithPath: root).deletingLastPathComponent().path
        return HStack(spacing: 8) {
            Text(URL(fileURLWithPath: root).lastPathComponent)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(root)
            Spacer(minLength: 4)
            iconButton("arrow.up", "Parent folder", disabled: parent == root) {
                explorer.browse(parent)
            }
            iconButton(store.isPinned(folder: root) ? "pin.slash" : "pin",
                       store.isPinned(folder: root) ? "Unpin folder" : "Pin folder") {
                store.togglePin(folder: root)
            }
            iconButton(explorer.showHidden ? "eye.slash" : "eye",
                       explorer.showHidden ? "Hide hidden files" : "Show hidden files") {
                explorer.showHidden.toggle()
            }
            iconButton("arrow.clockwise", "Refresh") {
                explorer.refresh()
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private func iconButton(_ symbol: String, _ label: String,
                            disabled: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
        }
        .buttonStyle(.borderless)
        .help(label)
        .accessibilityLabel(label)
        .disabled(disabled)
    }

    @ViewBuilder
    private func explorerRow(_ row: FileExplorer.Row) -> some View {
        let indent = CGFloat(row.depth) * 14
        switch row.kind {
        case let .entry(entry, expanded):
            entryRow(entry, expanded: expanded, indent: indent)
        case .loading:
            ProgressView()
                .controlSize(.small)
                .padding(.leading, indent)
        case .unreadable:
            Label("Can't read folder", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .padding(.leading, indent)
        case let .more(count):
            Text("\(count) more not shown")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, indent)
        }
    }

    private func entryRow(_ entry: FileEntry, expanded: Bool, indent: CGFloat) -> some View {
        let row = HStack(spacing: 4) {
            if entry.isDirectory {
                Button {
                    explorer.toggle(entry.path)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .frame(width: 12)
                            .accessibilityHidden(true)
                        Image(systemName: "folder")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(entry.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Collapse \(entry.name)" : "Expand \(entry.name)")
            } else {
                Spacer().frame(width: 12)
                Image(systemName: "doc")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(entry.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            rowAction(for: entry, visible: hoveredPath == entry.path)
        }
        .padding(.leading, indent)
        .modifier(SidebarRowStyle(selected: false, hovering: hoveredPath == entry.path))
        .onHover { inside in
            if inside { hoveredPath = entry.path } else if hoveredPath == entry.path { hoveredPath = nil }
        }
        .contextMenu {
            if entry.isDirectory {
                Button("cd Here") { model.changeDirectory(to: entry.path) }
                Button("Open in New Tab") { model.newTab(folder: entry.path) }
            }
            Button("Insert Path") { model.insert(path: entry.path) }
            Button("Copy Path") { copyPath(entry.path) }
            if entry.isDirectory { pinButton(entry.path) }
            Button("Reveal in Finder") { reveal(entry.path) }
        }

        // Files only: double click inserts the path. Folders get no tap gesture here, so
        // their single click is not delayed.
        return Group {
            if entry.isDirectory {
                row
            } else {
                row
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { model.insert(path: entry.path) }
                    .accessibilityAction(named: "Insert path") { model.insert(path: entry.path) }
            }
        }
    }

    /// Small hover button at the end of an explorer row: "cd here" for folders, "Insert path" for files.
    /// Hidden rows stay in the accessibility tree but take no clicks.
    @ViewBuilder
    private func rowAction(for entry: FileEntry, visible: Bool) -> some View {
        if entry.isDirectory {
            Button { model.changeDirectory(to: entry.path) } label: {
                Image(systemName: "terminal")
            }
            .help("cd into this folder")
            .accessibilityLabel("cd here")
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
        } else {
            Button { model.insert(path: entry.path) } label: {
                Image(systemName: "text.cursor")
            }
            .help("Insert this path into the terminal")
            .accessibilityLabel("Insert path")
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
        }
    }

    // MARK: Shared

    private func pinButton(_ folder: String) -> some View {
        Button(store.isPinned(folder: folder) ? "Unpin" : "Pin") {
            store.togglePin(folder: folder)
        }
    }

    private func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    private func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}

/// Folder name with its parent folder's name, on one line. The tooltip has the full path.
private struct FolderLabel: View {
    let path: String

    var body: some View {
        let url = URL(fileURLWithPath: path)
        HStack(spacing: 6) {
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            Spacer(minLength: 4)
            Text(url.deletingLastPathComponent().lastPathComponent)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(path)
    }
}
