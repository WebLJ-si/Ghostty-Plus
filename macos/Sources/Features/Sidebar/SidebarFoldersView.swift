import SwiftUI

/// "Folders" panel: recent folders and a button for the macOS open panel.
struct SidebarFoldersView: View {
    @ObservedObject var model: SidebarModel
    @ObservedObject var store: SidebarStore

    var body: some View { Color.clear }
}
