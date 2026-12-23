import SwiftUI

/// "Tabs" panel: open tabs on top; pinned commands and pinned folders at the bottom.
struct SidebarTabsView: View {
    @ObservedObject var model: SidebarModel
    @ObservedObject var store: SidebarStore

    @State private var showingNewCommand = false
    @State private var editingCommand: PinnedCommand?

    /// The current folder can be pinned only when it is known and not pinned yet.
    private var canPinCurrentFolder: Bool {
        guard let pwd = model.pwd else { return false }
        return !store.isPinned(folder: pwd)
    }

    var body: some View {
        VStack(spacing: 0) {
            tabsSection
                .frame(maxHeight: .infinity)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    commandsSection
                    foldersSection
                }
                .padding(.vertical, 8)
            }
            .frame(maxHeight: 260)
        }
        .frame(width: 240)
    }

    // MARK: - Open tabs

    private var tabsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("Open Tabs") {
                Button { model.newTab() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help("New Tab")
                    .accessibilityLabel("New Tab")
            }

            if model.tabs.isEmpty {
                emptyText("No open tabs.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(model.tabs) { tab in
                            TabRow(tab: tab, selected: tab.isSelected) {
                                model.select(tab: tab.id)
                            } onClose: {
                                model.close(tab: tab.id)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                }
            }
        }
    }

    // MARK: - Pinned commands

    private var commandsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("Pinned Commands") {
                Button { showingNewCommand = true } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help("Pin Command")
                    .accessibilityLabel("Pin Command")
                    .popover(isPresented: $showingNewCommand) {
                        CommandEditorView(existing: nil) { name, command in
                            store.addCommand(name: name, command: command)
                            showingNewCommand = false
                        } onClose: {
                            showingNewCommand = false
                        }
                    }
            }
            .popover(item: $editingCommand) { command in
                CommandEditorView(existing: command) { name, text in
                    var updated = command
                    updated.name = name.isEmpty ? text : name
                    updated.command = text
                    store.updateCommand(updated)
                    editingCommand = nil
                } onClose: {
                    editingCommand = nil
                }
            }

            if store.commands.isEmpty {
                emptyText("No pinned commands. Click + to add one.")
            } else {
                ForEach(Array(store.commands.enumerated()), id: \.element.id) { index, command in
                    HoverRow(selected: false) {
                        model.run(command: command.command)
                    } content: {
                        HStack(spacing: 6) {
                            Image(systemName: "terminal")
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                                .accessibilityHidden(true)
                            Text(command.name)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 0)
                        }
                    }
                    .help(command.command)
                    .contextMenu {
                        Button("Edit") { editingCommand = command }
                        Button("Move Up") { store.moveCommand(id: command.id, by: -1) }
                            .disabled(index == 0)
                        Button("Move Down") { store.moveCommand(id: command.id, by: 1) }
                            .disabled(index == store.commands.count - 1)
                        Divider()
                        Button("Remove") { store.removeCommand(id: command.id) }
                    }
                }
                .padding(.horizontal, 6)
            }
        }
    }

    // MARK: - Pinned folders

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("Pinned Folders") {
                Button {
                    if let pwd = model.pwd { store.togglePin(folder: pwd) }
                } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .disabled(!canPinCurrentFolder)
                    .help("Pin Current Folder")
                    .accessibilityLabel("Pin Current Folder")
            }

            if store.pinnedFolders.isEmpty {
                emptyText("No pinned folders. Click + to pin the current folder.")
            } else {
                ForEach(store.pinnedFolders, id: \.self) { folder in
                    HoverRow(selected: false) {
                        model.changeDirectory(to: folder)
                    } content: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                                .accessibilityHidden(true)
                            Text(folderName(folder))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 0)
                        }
                    }
                    .help(folder)
                    .contextMenu {
                        Button("Open in New Tab") { model.newTab(folder: folder) }
                        Button("Remove Pin") { store.togglePin(folder: folder) }
                    }
                }
                .padding(.horizontal, 6)
            }
        }
    }

    // MARK: - Helpers

    private func sectionHeader<Trailing: View>(
        _ title: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private func emptyText(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func folderName(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }
}

/// One tab row: title, abbreviated pwd, and a close button shown on hover.
private struct TabRow: View {
    let tab: SidebarTab
    let selected: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(tab.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let pwd = tab.pwd {
                        Text((pwd as NSString).abbreviatingWithTildeInPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .opacity(hovering ? 1 : 0)
            // Hidden buttons must not take clicks; VoiceOver still reaches them.
            .allowsHitTesting(hovering)
            .help("Close Tab")
            .accessibilityLabel("Close Tab")
        }
        .modifier(SidebarRowStyle(selected: selected, hovering: hovering))
        .onHover { hovering = $0 }
    }
}

/// A sidebar row: native selection and hover highlight with the shared row padding.
/// Apply it to a row's whole content so the highlight covers the full row.
struct SidebarRowStyle: ViewModifier {
    let selected: Bool
    let hovering: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(selected ? Color.accentColor.opacity(0.2)
                          : hovering ? Color.primary.opacity(0.08)
                          : Color.clear)
            )
            .contentShape(Rectangle())
    }
}

/// A clickable sidebar row: a real button (keyboard and VoiceOver) with the shared row style.
private struct HoverRow<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(SidebarRowStyle(selected: selected, hovering: hovering))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Name and command form shown in a popover. Return saves, Esc cancels.
private struct CommandEditorView: View {
    let existing: PinnedCommand?
    let onSave: (String, String) -> Void
    let onClose: () -> Void

    @State private var name: String
    @State private var command: String

    init(existing: PinnedCommand?, onSave: @escaping (String, String) -> Void, onClose: @escaping () -> Void) {
        self.existing = existing
        self.onSave = onSave
        self.onClose = onClose
        _name = State(initialValue: existing?.name ?? "")
        _command = State(initialValue: existing?.command ?? "")
    }

    private var trimmedCommand: String {
        command.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(existing == nil ? "Pin Command" : "Edit Command")
                .font(.headline)

            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Name")
                .onSubmit(save)

            TextField("Command", text: $command)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Command")
                .onSubmit(save)

            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedCommand.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private func save() {
        guard !trimmedCommand.isEmpty else { return }
        onSave(name.trimmingCharacters(in: .whitespacesAndNewlines), trimmedCommand)
    }
}
