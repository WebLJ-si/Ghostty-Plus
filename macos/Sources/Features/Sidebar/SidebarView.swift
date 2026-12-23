import SwiftUI

/// The sidebar column: a panel switcher above the chosen panel.
struct SidebarView: View {
    static let width: CGFloat = 240

    @ObservedObject var model: SidebarModel
    @ObservedObject var store: SidebarStore

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pill
    /// +1 when the last switch moved right, -1 when it moved left. Sets the slide direction.
    @State private var direction: CGFloat = 1

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                switcher
                ZStack { panel }
                    .frame(maxHeight: .infinity)
                    .clipped()
                AgentDockView(monitor: .shared)
            }
            .frame(width: Self.width)
            .frame(maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()
        }
    }

    /// Four segments with a pill that slides under the selected one.
    private var switcher: some View {
        HStack(spacing: 2) {
            ForEach(SidebarPanel.allCases, id: \.self) { item in
                let selected = store.panel == item
                Button { select(item) } label: {
                    Image(systemName: item.symbol)
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .contentShape(Rectangle())
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color(nsColor: .controlBackgroundColor))
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                }
                .buttonStyle(.plain)
                .foregroundStyle(selected ? .primary : .secondary)
                .accessibilityLabel(item.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(item.rawValue)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        .padding(8)
    }

    /// The chosen panel. Keyed by panel so a switch crossfades and slides the new one in.
    private var panel: some View {
        Group {
            switch store.panel {
            case .tabs: SidebarTabsView(model: model, store: store)
            case .folders: SidebarFoldersView(model: model, store: store)
            case .shortcuts: SidebarShortcutsView(model: model)
            case .git: SidebarGitView(model: model)
            }
        }
        .id(store.panel)
        .transition(reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(x: direction * SidebarMotion.slide)),
            removal: .opacity
        ))
    }

    private func select(_ item: SidebarPanel) {
        guard item != store.panel else { return }
        let from = SidebarPanel.allCases.firstIndex(of: store.panel) ?? 0
        let to = SidebarPanel.allCases.firstIndex(of: item) ?? 0
        direction = to > from ? 1 : -1
        withAnimation(reduceMotion ? SidebarMotion.fade : SidebarMotion.select) {
            store.panel = item
        }
    }
}

/// Title and trailing buttons at the top of every panel and section. One style and padding for all of them.
struct SidebarPanelHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: () -> Trailing

    init(_ title: String, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }
}

/// Puts the sidebar beside the terminal in terminal windows. It is a sibling of the terminal
/// rather than an overlay, so it follows the titlebar safe area and stays below the traffic lights.
struct SidebarHost<Content: View>: View {
    let model: SidebarModel
    @ObservedObject private var store = SidebarStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let content: Content

    init(model: SidebarModel, @ViewBuilder content: () -> Content) {
        self.model = model
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 0) {
            // The width changes at once so the terminal resizes once. Only the sidebar's content
            // fades and slides, inside a frame that is already at its final width.
            SidebarView(model: model, store: store)
                .opacity(store.isVisible ? 1 : 0)
                .offset(x: (store.isVisible || reduceMotion) ? 0 : -SidebarMotion.slide)
                .animation(reduceMotion ? SidebarMotion.fade : SidebarMotion.panel, value: store.isVisible)
                .frame(width: store.isVisible ? SidebarView.width : 0, alignment: .leading)
                .clipped()
                // Hidden, the sidebar keeps its width 0 in the tree; disabling it stops Tab from reaching its fields.
                .disabled(!store.isVisible)
                .accessibilityHidden(!store.isVisible)
            content
        }
    }
}
