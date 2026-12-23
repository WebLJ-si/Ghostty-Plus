import SwiftUI

/// Bottom of the sidebar: one card or square per agent. Takes no space while there are none.
struct AgentDockView: View {
    @ObservedObject var monitor: AgentMonitor
    /// The sidebar's own height cap for the list, so the dock never pushes the panel out.
    var maxHeight: CGFloat = 320

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("sidebar.agents.collapsed") private var collapsed = false
    @State private var width: CGFloat = SidebarStore.defaultWidth
    @State private var bodyHeight: CGFloat = 0
    @State private var selectedID: String?

    private static let inset: CGFloat = 8

    var body: some View {
        VStack(spacing: 0) {
            if !monitor.sessions.isEmpty {
                SidebarPanelHeader("Agents") {
                    Text("\(monitor.sessions.filter(\.isWorking).count) working")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button {
                        withAnimation(reduceMotion ? SidebarMotion.fade : SidebarMotion.panel) { collapsed.toggle() }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(collapsed ? -90 : 0))
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(collapsed ? "Expand agents" : "Collapse agents")
                }
                if !collapsed {
                    list
                        .transition(.opacity)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .background(GeometryReader { Color.clear.preference(key: DockWidthKey.self, value: $0.size.width) })
        .onPreferenceChange(DockWidthKey.self) { width = $0 }
        .animation(reduceMotion ? SidebarMotion.fade : .easeInOut(duration: 0.25), value: monitor.sessions.isEmpty)
        .onAppear { monitor.subscribe() }
        .onDisappear { monitor.unsubscribe() }
    }

    /// Scrolls once the cards pass about half the sidebar, so the dock never takes over the sidebar.
    private var list: some View {
        let sessions = monitor.sessions
        let style = AgentLayout.style(count: sessions.count)
        let inner = width - 2 * Self.inset
        let columns = AgentLayout.columns(for: style, width: inner)
        let side = AgentLayout.tileSide(width: inner, columns: columns)
        let parents = Set(sessions.compactMap(\.parentID))

        let cards = ForEach(sessions) { session in
            AgentCard(
                session: session,
                style: style,
                side: side,
                subagent: session.parentID != nil,
                linked: session.parentID != nil || parents.contains(session.id),
                selected: $selectedID
            )
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85)))
        }

        // One grid for every count, so changing the style never rebuilds the cards or closes their popovers.
        let kind: GridItem.Size = style == .tiles ? .fixed(side) : .flexible()

        return ScrollView {
            LazyVGrid(
                columns: Array(repeating: GridItem(kind, spacing: AgentLayout.spacing), count: columns),
                spacing: AgentLayout.spacing
            ) { cards }
            .padding(Self.inset)
            .background(GeometryReader { Color.clear.preference(key: DockHeightKey.self, value: $0.size.height) })
            .animation(reduceMotion ? SidebarMotion.fade : .easeInOut(duration: 0.25), value: sessions.map(\.id))
        }
        .frame(height: min(bodyHeight, maxHeight))
        .onPreferenceChange(DockHeightKey.self) { bodyHeight = $0 }
        .onChange(of: sessions.map(\.id)) { ids in
            if let open = selectedID, !ids.contains(open) { selectedID = nil }
        }
    }
}

private struct DockWidthKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct DockHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
