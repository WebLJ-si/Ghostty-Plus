import SwiftUI

/// The sidebar column: a Tabs / Files switch above the chosen panel.
struct SidebarView: View {
    static let width: CGFloat = 240

    @ObservedObject var model: SidebarModel
    @ObservedObject var store: SidebarStore

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Picker("Panel", selection: $store.panel) {
                    ForEach(SidebarPanel.allCases, id: \.self) { Image(systemName: $0.symbol)
                        .accessibilityLabel($0.rawValue)
                        .help($0.rawValue)
                        .tag($0)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(8)

                switch store.panel {
                case .tabs: SidebarTabsView(model: model, store: store)
                case .folders: SidebarFoldersView(model: model, store: store)
                case .shortcuts: SidebarShortcutsView(model: model)
                case .git: SidebarGitView(model: model)
                }
            }
            .frame(width: Self.width)
            .frame(maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()
        }
    }
}

/// Puts the sidebar beside the terminal in terminal windows. It is a sibling of the terminal
/// rather than an overlay, so it follows the titlebar safe area and stays below the traffic lights.
struct SidebarHost<Content: View>: View {
    let model: SidebarModel
    @ObservedObject private var store = SidebarStore.shared
    let content: Content

    init(model: SidebarModel, @ViewBuilder content: () -> Content) {
        self.model = model
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 0) {
            if store.isVisible {
                SidebarView(model: model, store: store)
            }
            content
        }
    }
}
