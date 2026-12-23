import SwiftUI

/// The sidebar column: a panel switcher above the chosen panel.
struct SidebarView: View {
    @ObservedObject var model: SidebarModel
    @ObservedObject var store: SidebarStore
    /// The width to show, already fitted to the window by `SidebarHost`.
    let width: CGFloat
    /// The widest the sidebar may be in this window; the drag handle stops here.
    let limit: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var pill
    /// +1 when the last switch moved right, -1 when it moved left. Sets the slide direction.
    @State private var direction: CGFloat = 1
    @State private var height: CGFloat = 640

    var body: some View {
        VStack(spacing: 0) {
            switcher
            ZStack { panel }
                .frame(maxHeight: .infinity)
                .clipped()
            // Hidden, the sidebar keeps width 0 in the tree, so the dock must not poll or animate.
            if store.isVisible {
                AgentDockView(monitor: .shared, maxHeight: height * 0.5)
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { height = geo.size.height }
                .onChange(of: geo.size.height) { height = $0 }
        })
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
        }
        .overlay(alignment: .trailing) {
            SidebarResizeHandle(store: store, width: width, limit: limit)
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

/// Drag handle on the sidebar's trailing edge. A drag follows the pointer from where it was grabbed;
/// the width is saved when the drag ends. Double-click resets the width.
private struct SidebarResizeHandle: View {
    @ObservedObject var store: SidebarStore
    let width: CGFloat
    let limit: CGFloat
    /// The width when the current drag began; nil between drags.
    @State private var dragStart: CGFloat?
    @State private var cursorPushed = false

    var body: some View {
        Color.clear
            .frame(width: 6)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside && store.isVisible { pushCursor() } else { popCursor() }
            }
            .onChange(of: store.isVisible) { visible in
                if !visible { popCursor() }
            }
            .onDisappear(perform: popCursor)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStart ?? width
                        dragStart = start
                        store.setWidth(start + value.translation.width, limit: limit)
                    }
                    .onEnded { _ in
                        dragStart = nil
                        store.saveWidth()
                    }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { store.resetWidth() })
            .accessibilityElement()
            .accessibilityLabel("Sidebar width")
            .accessibilityValue("\(Int(width)) points")
            .accessibilityAdjustableAction { direction in
                store.setWidth(width + (direction == .increment ? 10 : -10), limit: limit)
                store.saveWidth()
            }
    }

    private func pushCursor() {
        guard !cursorPushed else { return }
        NSCursor.resizeLeftRight.push()
        cursorPushed = true
    }

    private func popCursor() {
        guard cursorPushed else { return }
        NSCursor.pop()
        cursorPushed = false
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
        GeometryReader { proxy in
            let limit = proxy.size.width - SidebarStore.minTerminalWidth
            let width = SidebarStore.fit(store.width, limit: limit)
            HStack(spacing: 0) {
                // The width changes at once so the terminal resizes once. Only the sidebar's content
                // fades and slides, inside a frame that is already at its final width.
                SidebarView(model: model, store: store, width: width, limit: limit)
                    .opacity(store.isVisible ? 1 : 0)
                    .offset(x: (store.isVisible || reduceMotion) ? 0 : -SidebarMotion.slide)
                    .animation(reduceMotion ? SidebarMotion.fade : SidebarMotion.panel, value: store.isVisible)
                    .frame(width: store.isVisible ? width : 0, alignment: .leading)
                    .clipped()
                    // Hidden, the sidebar keeps its width 0 in the tree; disabling it stops Tab from reaching its fields.
                    .disabled(!store.isVisible)
                    .accessibilityHidden(!store.isVisible)
                content
            }
        }
    }
}
