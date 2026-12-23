import AppKit
import Combine

struct SidebarTab: Identifiable, Equatable {
    let id: ObjectIdentifier
    var title: String
    var pwd: String?
    var isSelected: Bool
}

/// Per-window bridge between the sidebar views and the terminal. Views only talk to this.
@MainActor
final class SidebarModel: ObservableObject {
    /// The tabs of this window, in tab bar order.
    @Published var tabs: [SidebarTab] = []
    /// Working directory of the focused terminal, if known.
    @Published var pwd: String?

    func refresh() {}
    func select(tab: SidebarTab.ID) {}
    func close(tab: SidebarTab.ID) {}
    /// Open a new tab, optionally starting in `folder`.
    func newTab(folder: String? = nil) {}
    /// Type `command` into the focused terminal and press Return (only typed, not run, if busy).
    func run(command: String) {}
    /// `cd` the focused terminal into `folder` (opens a new tab instead if it is busy).
    func changeDirectory(to folder: String) {}
    /// Insert the shell-escaped `path` at the cursor without running anything.
    func insert(path: String) {}
}
