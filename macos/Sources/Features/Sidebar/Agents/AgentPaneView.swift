import SwiftUI

/// Right-hand split beside the terminal: the agents working for this tab's session right now.
/// Takes no space when there are none, and steps aside while the terminal needs the width.
struct AgentPaneView: View {
    @ObservedObject var pane: AgentPaneModel
    /// Width left of the sidebar, shared by the terminal and this pane.
    let available: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Session whose detail popover is open; held here so a re-layout does not close it.
    @State private var selected: String?

    private static let inset: CGFloat = 8
    private static let minTerminal: CGFloat = 420

    private var width: CGFloat { min(360, max(260, available * 0.3)) }
    private var shown: Bool { !pane.agents.isEmpty && available - width >= Self.minTerminal }

    var body: some View {
        // A ZStack, not a Group: it must exist while empty, or onAppear never starts the model.
        ZStack {
            if shown {
                HStack(spacing: 0) {
                    Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
                    VStack(spacing: 0) {
                        header
                        list
                    }
                }
                .frame(width: width)
                .background(Color(nsColor: .windowBackgroundColor))
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? SidebarMotion.fade : SidebarMotion.panel, value: shown)
        .onAppear { pane.start() }
        .onDisappear { pane.stop() }
    }

    private var header: some View {
        SidebarPanelHeader("Agents") {
            Text("\(pane.agents.count) working")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Button { pane.dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Hide until another agent starts")
            .accessibilityLabel("Hide agents")
        }
        .padding(.top, 4)
    }

    /// Up to three agents share the height like terminal splits; more become a grid.
    @ViewBuilder private var list: some View {
        let style = AgentLayout.style(count: pane.agents.count)
        let inner = width - 2 * Self.inset
        let columns = style == .detailed ? 1 : AgentLayout.columns(for: style, width: inner)
        let side = AgentLayout.tileSide(width: inner, columns: columns)

        let cards = ForEach(pane.agents) { session in
            AgentCard(
                session: session,
                style: style,
                side: side,
                linked: true,
                fills: style == .detailed,
                selected: $selected
            )
        }

        if style == .detailed {
            VStack(spacing: AgentLayout.spacing) { cards }
                .padding(Self.inset)
        } else {
            let kind: GridItem.Size = style == .tiles ? .fixed(side) : .flexible()
            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(kind, spacing: AgentLayout.spacing), count: columns),
                    spacing: AgentLayout.spacing
                ) { cards }
                .padding(Self.inset)
            }
        }
    }
}
