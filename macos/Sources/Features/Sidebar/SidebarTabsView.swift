import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// "Tabs" panel: open tabs on top; one list of pinned commands and folders at the bottom.
struct SidebarTabsView: View {
    @ObservedObject var model: SidebarModel
    @ObservedObject var store: SidebarStore

    @State private var showingNewPin = false
    @State private var editingPin: Pin?
    @State private var folderDropTargeted = false
    @State private var endTargeted = false
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                pinnedSection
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
                            TabRow(tab: tab, selected: tab.isSelected, selection: selection) {
                                model.select(tab: tab.id)
                            } onClose: {
                                model.close(tab: tab.id)
                            }
                            .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                    .animation(reduceMotion ? SidebarMotion.fade : SidebarMotion.select, value: model.tabs)
                }
            }
        }
    }

    // MARK: - Pinned

    private var pinnedSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader("Pinned") {
                Menu {
                    Button("New Command Pin…") { showingNewPin = true }
                    Button("Pin Current Folder") {
                        if let pwd = model.pwd { store.pinFolder(path: pwd) }
                    }
                    .disabled(!canPinCurrentFolder)
                    Button("Choose Folder…") { chooseFolder() }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Add Pin")
                .accessibilityLabel("Add Pin")
                .popover(isPresented: $showingNewPin) {
                    PinEditorView(existing: nil, kind: .command, defaultColor: store.nextColor) { pin in
                        store.addCommand(name: pin.name, command: pin.value, color: pin.color)
                        showingNewPin = false
                        model.focusTerminal()
                    } onClose: {
                        showingNewPin = false
                        model.focusTerminal()
                    }
                }
            }
            .popover(item: $editingPin) { pin in
                PinEditorView(existing: pin, kind: pin.kind, defaultColor: pin.color) { updated in
                    store.updatePin(updated)
                    editingPin = nil
                    model.focusTerminal()
                } onClose: {
                    editingPin = nil
                    model.focusTerminal()
                }
            }

            if store.pins.isEmpty {
                emptyText("No pins yet. Use + to add a command or folder, or drop folders here.")
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(store.pins) { pin in
                        PinRow(pin: pin, store: store, model: model) {
                            editingPin = pin
                        }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                    }
                    // Dropping a pin here moves it to the end of the list. The insertion line shows where.
                    ZStack(alignment: .top) {
                        Color.clear
                        if endTargeted {
                            Capsule().fill(Color.accentColor).frame(height: 2)
                        }
                    }
                    .frame(height: 24)
                    .contentShape(Rectangle())
                    .onDrop(of: [UTType.plainText], isTargeted: $endTargeted) { providers in
                        store.acceptPinDrop(providers)
                    }
                }
                .padding(.horizontal, 6)
                .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: store.pins)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            store.pinDroppedFolders(urls)
        } isTargeted: { folderDropTargeted = $0 }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .opacity(folderDropTargeted ? 1 : 0)
        )
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Pin"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.pinFolder(path: url.path)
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
}

/// One tab row: title, abbreviated pwd, and a close button shown on hover.
private struct TabRow: View {
    let tab: SidebarTab
    let selected: Bool
    /// Shared with the other rows so the selected highlight slides from one row to the next.
    let selection: Namespace.ID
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
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(0.2))
                    .matchedGeometryEffect(id: "selection", in: selection)
            } else if hovering {
                RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08))
            }
        }
        .contentShape(Rectangle())
        .animation(SidebarMotion.hover, value: hovering)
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
