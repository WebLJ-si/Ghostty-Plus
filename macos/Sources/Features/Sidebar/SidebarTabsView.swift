import SwiftUI

/// "Tabs" panel: open tabs on top; pinned commands and pinned folders at the bottom.
struct SidebarTabsView: View {
    @ObservedObject var model: SidebarModel
    @ObservedObject var store: SidebarStore

    var body: some View { Color.clear }
}
