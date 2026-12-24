import AppKit
import SwiftUI

/// "Folders" panel: a button for the system file browser, a filter, and the recent folders.
struct SidebarFoldersView: View {
    @ObservedObject var model: SidebarModel
    @ObservedObject var store: SidebarStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filter = ""
    /// Recent folders that no longer exist. Checked off the main thread.
    @State private var missing: Set<String> = []

    private var filtered: [String] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return store.recentFolders }
        return store.recentFolders.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private var animation: Animation? { reduceMotion ? nil : SidebarMotion.panel }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.tmuxPick != nil {
                HStack(spacing: 6) {
                    Text("Click a folder to start tmux in it")
                        .font(.callout.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Cancel") { model.tmuxPick = nil }
                        .controlSize(.small)
                }
                .padding(.horizontal, 12)
            }

            Button(action: browse) {
                Label("Browse…", systemImage: "folder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .padding(.horizontal, 8)
            .help("Choose a folder or file in the macOS file browser")

            TextField("Filter folders", text: $filter)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 8)
                .accessibilityLabel("Filter recent folders")
                // Return enters the first match, Esc clears the filter and returns to the terminal.
                .onSubmit {
                    if let first = filtered.first { open(first) }
                }
                .onExitCommand {
                    filter = ""
                    model.focusTerminal()
                }

            SidebarPanelHeader("Recent") {
                Button("Clear", action: clear)
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(store.recentFolders.isEmpty)
            }

            if store.recentFolders.isEmpty {
                emptyState("No recent folders yet.\nFolders you visit in the terminal appear here.")
            } else if filtered.isEmpty {
                emptyState("No matching folders.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filtered, id: \.self) { path in
                            FolderRow(
                                model: model,
                                path: path,
                                pinned: store.isPinned(folder: path),
                                missing: missing.contains(path),
                                open: { open(path) },
                                togglePin: { store.togglePin(folder: path) }
                            )
                            .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, 6)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.vertical, 4)
        .animation(animation, value: filtered)
        .task(id: store.recentFolders) { await checkExistence() }
        // Leaving the panel ends the pick.
        .onDisappear { model.tmuxPick = nil }
    }

    private func emptyState(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.top, 24)
    }

    /// Starts the pending tmux session in `path`, or cd's there when none is pending.
    private func open(_ path: String) {
        guard let name = model.tmuxPick else {
            model.changeDirectory(to: path)
            return
        }
        guard !missing.contains(path), model.newTmuxSession(name: name, folder: path) else {
            NSSound.beep()
            return
        }
        model.tmuxPick = nil
        withAnimation(reduceMotion ? SidebarMotion.fade : SidebarMotion.select) { store.panel = .tmux }
    }

    private func clear() {
        withAnimation(animation) { store.clearRecents() }
    }

    /// Opens the native open panel without blocking the terminal. Nothing is opened or run here:
    /// a directory is cd'ed into and a file's escaped path is inserted, as the other panels do.
    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = model.tmuxPick == nil
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = model.pwd.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            choose(url.path)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    private func choose(_ path: String) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return }
        if isDirectory.boolValue {
            open(path)
        } else {
            model.insert(path: path)
        }
    }

    /// Marks recent folders that have been removed or moved. The file system is read off the main thread.
    private func checkExistence() async {
        let folders = store.recentFolders
        missing = await Task.detached(priority: .utility) {
            Set(folders.filter { !FileManager.default.fileExists(atPath: $0) })
        }.value
    }
}

/// One recent folder: click to cd, hover buttons for pin and new tab, context menu for the rest.
private struct FolderRow: View {
    @ObservedObject var model: SidebarModel
    let path: String
    let pinned: Bool
    let missing: Bool
    let open: () -> Void
    let togglePin: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var name: String { (path as NSString).lastPathComponent }

    private var parent: String {
        ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
    }

    var body: some View {
        HStack(spacing: 6) {
            // A plain view, not a Button: a Button swallows the mouse-down, so .draggable never starts.
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).lineLimit(1)
                    Text(parent)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .help(missing ? "\(path) (no longer exists)" : path)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityValue(parent)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, open)

            HStack(spacing: 2) {
                hoverButton(pinned ? "pin.fill" : "pin", pinned ? "Unpin" : "Pin", togglePin)
                hoverButton("plus.rectangle.on.rectangle", "Open in New Tab") { model.newTab(folder: path) }
            }
            .opacity(hovering || pinned ? 1 : 0)
        }
        .modifier(SidebarRowStyle(selected: false, hovering: hovering))
        .opacity(missing ? 0.45 : 1)
        .animation(reduceMotion ? nil : SidebarMotion.hover, value: hovering)
        .onHover { hovering = $0 }
        .draggable(URL(fileURLWithPath: path))
        .contextMenu {
            Button("Open in New Tab") { model.newTab(folder: path) }
            Button(pinned ? "Unpin" : "Pin", action: togglePin)
            Divider()
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
        }
    }

    private func hoverButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(label)
        .accessibilityLabel(label)
    }
}
