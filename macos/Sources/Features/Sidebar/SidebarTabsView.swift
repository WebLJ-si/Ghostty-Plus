import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// "Tabs" panel: open tabs on top; one list of pinned commands and folders at the bottom.
struct SidebarTabsView: View {
    @ObservedObject var model: SidebarModel
    @ObservedObject var store: SidebarStore

    @State private var showingNewPin = false
    @State private var folderDropTargeted = false
    @State private var endTargeted = false
    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The current folder can be pinned only when it is known and not pinned yet.
    private var canPinCurrentFolder: Bool {
        guard let pwd = model.pwd else { return false }
        return !store.isPinned(folder: pwd)
    }

    private var selectedTab: SidebarTab? {
        model.tabs.first { $0.isSelected }
    }

    var body: some View {
        VStack(spacing: 0) {
            tabsSection
                .frame(maxHeight: .infinity)

            Divider()

            pinnedSection
                .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Open tabs

    private var tabsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SidebarPanelHeader("Open Tabs") {
                HStack(spacing: 8) {
                    Menu {
                        SplitMenuItems(
                            canSplit: selectedTab?.canSplit ?? false,
                            isSplit: selectedTab?.isSplit ?? false
                        ) { model.split($0) }
                    } label: {
                        Image(systemName: "rectangle.split.2x1")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Split")
                    .accessibilityLabel("Split")

                    HStack(spacing: 2) {
                        Button { model.newTab() } label: { Image(systemName: "plus") }
                            .buttonStyle(.borderless)
                            .help("New Tab")
                            .accessibilityLabel("New Tab")

                        newTabMenu
                    }
                }
            }

            if model.tabs.isEmpty {
                emptyText("No open tabs.")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(model.tabs) { tab in
                            TabRow(tab: tab, selected: tab.isSelected, selection: selection,
                                   multipleTabs: model.tabs.count > 1) {
                                model.select(tab: tab.id)
                            } onClose: {
                                model.close(tab: tab.id)
                            } onSplit: { action in
                                model.split(action, in: tab.id)
                            } onRename: {
                                model.rename(tab: tab.id)
                            } onColor: { color in
                                model.setColor(color, tab: tab.id)
                            } onMoveToNewWindow: {
                                model.moveToNewWindow(tab: tab.id)
                            } onCloseOthers: {
                                model.closeOtherTabs(tab: tab.id)
                            }
                            .modifier(SidebarReorderRow(type: .sidebarTab, key: SidebarModel.dragKey(tab.id)) {
                                model.moveTab(dragKey: $0, before: tab.id)
                            })
                            .transition(.opacity)
                        }
                        SidebarReorderEnd(type: .sidebarTab) { model.moveTab(dragKey: $0, before: nil) }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                    .animation(reduceMotion ? SidebarMotion.fade : SidebarMotion.select, value: model.tabs)
                }
            }
        }
    }

    /// Tabs that start with something other than the default shell.
    private var newTabMenu: some View {
        Menu {
            Menu("Shell") {
                ForEach(SidebarShells.installed, id: \.self) { path in
                    Button(path) { model.newTab(running: SidebarShells.loginCommand(path), folder: model.pwd) }
                }
            }
            if Tmux.executable != nil {
                Button("New tmux Session") { _ = model.newTmuxSession(name: "") }
            }
            ForEach(AgentTool.allCases.filter(\.isInstalled), id: \.self) { tool in
                Button(tool.title) { model.newTab(running: tool.command, folder: model.pwd) }
            }
            Divider()
            Button("Restore Closed Tabs") { (NSApp.delegate as? AppDelegate)?.restoreClosedTabs(nil) }
        } label: {
            Image(systemName: "chevron.down")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("New Tab With…")
        .accessibilityLabel("New Tab With")
    }

    // MARK: - Pinned

    private var pinnedSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Outside the scroll view, so the header and its + stay visible when the list is long.
            SidebarPanelHeader("Pinned") {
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

            ScrollView {
                pinsList
                    .padding(.vertical, 8)
            }
            .frame(maxHeight: 260)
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

    @ViewBuilder
    private var pinsList: some View {
        if store.pins.isEmpty {
            emptyText("No pins yet. Use + to add a command or folder, or drop folders here.")
        } else {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(store.pins) { pin in
                    PinRow(pin: pin, store: store, model: model)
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
    /// Move to New Window and Close Other Tabs need a second tab.
    let multipleTabs: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    let onSplit: (SidebarSplit) -> Void
    let onRename: () -> Void
    let onColor: (TerminalTabColor) -> Void
    let onMoveToNewWindow: () -> Void
    let onCloseOthers: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            if let color = tab.tabColor.displayColor {
                Circle()
                    .fill(Color(color))
                    .frame(width: 7, height: 7)
                    .help(tab.tabColor.localizedName)
            }

            Group {
                if let agent = tab.agent {
                    AgentIcon(tool: agent)
                } else {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: tab.pwd ?? NSHomeDirectory()))
                        .resizable()
                }
            }
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)

            // Not a Button: a Button swallows the mouse-down, so the row could not be dragged.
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
            .onTapGesture(perform: onSelect)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, onSelect)

            if tab.isZoomed {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Split is zoomed")
                    .accessibilityLabel("Split is zoomed")
            }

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
        .contextMenu {
            Button("Rename Tab…", action: onRename)
            Menu("Tab Color") {
                ForEach(TerminalTabColor.allCases, id: \.self) { color in
                    Button { onColor(color) } label: {
                        Label(color.localizedName, systemImage: color == tab.tabColor ? "checkmark" : "circle")
                    }
                }
            }
            Menu("Split") {
                SplitMenuItems(canSplit: tab.canSplit, isSplit: tab.isSplit, run: onSplit)
            }
            Divider()
            Button("Move to New Window", action: onMoveToNewWindow)
                .disabled(!multipleTabs)
            Button("Close Other Tabs", action: onCloseOthers)
                .disabled(!multipleTabs)
        }
    }
}

/// The split commands, shared by the Open Tabs header menu and each tab's context menu.
private struct SplitMenuItems: View {
    let canSplit: Bool
    let isSplit: Bool
    let run: (SidebarSplit) -> Void

    var body: some View {
        item(.right, enabled: canSplit)
        item(.left, enabled: canSplit)
        item(.down, enabled: canSplit)
        item(.up, enabled: canSplit)
        item(.threeColumns, enabled: canSplit)
        item(.grid, enabled: canSplit)
        Divider()
        item(.equalize, enabled: canSplit && isSplit)
        item(.zoom, enabled: canSplit && isSplit)
    }

    private func item(_ split: SidebarSplit, enabled: Bool) -> some View {
        Button { run(split) } label: { Label(split.title, systemImage: split.symbol) }
            .disabled(!enabled)
    }
}

private extension SidebarSplit {
    var title: String {
        switch self {
        case .right: "Split Right"
        case .left: "Split Left"
        case .down: "Split Down"
        case .up: "Split Up"
        case .threeColumns: "Three Columns"
        case .grid: "2 × 2 Grid"
        case .equalize: "Equalize Splits"
        case .zoom: "Zoom Current Split"
        }
    }

    var symbol: String {
        switch self {
        case .right: "rectangle.righthalf.inset.filled"
        case .left: "rectangle.leadinghalf.inset.filled"
        case .down: "rectangle.bottomhalf.inset.filled"
        case .up: "rectangle.tophalf.inset.filled"
        case .threeColumns: "rectangle.split.3x1"
        case .grid: "rectangle.split.2x2"
        case .equalize: "inset.filled.topleft.topright.bottomleft.bottomright.rectangle"
        case .zoom: "arrow.up.left.and.arrow.down.right"
        }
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
