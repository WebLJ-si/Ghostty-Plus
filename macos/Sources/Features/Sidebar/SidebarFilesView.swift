import SwiftUI

/// "Files" panel: recent folders and a file explorer rooted at the current folder.
struct SidebarFilesView: View {
    @ObservedObject var model: SidebarModel
    @ObservedObject var store: SidebarStore

    var body: some View { Color.clear }
}
