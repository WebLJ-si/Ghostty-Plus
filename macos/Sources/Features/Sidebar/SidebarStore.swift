import Foundation

struct PinnedCommand: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var command: String
}

enum SidebarPanel: String, CaseIterable {
    case tabs = "Tabs"
    case files = "Files"
}

/// App-wide sidebar state (shared by every window and tab), persisted in UserDefaults.
final class SidebarStore: ObservableObject {
    static let shared = SidebarStore()
    static let recentLimit = 20

    @Published var isVisible = true
    @Published var panel: SidebarPanel = .tabs
    @Published private(set) var commands: [PinnedCommand] = []
    @Published private(set) var pinnedFolders: [String] = []
    /// Most recent first, no duplicates, at most `recentLimit` entries.
    @Published private(set) var recentFolders: [String] = []

    init(defaults: UserDefaults = .ghostty) {}

    /// Ignores blank commands. A blank name falls back to the command text.
    func addCommand(name: String, command: String) {}
    func updateCommand(_ command: PinnedCommand) {}
    func removeCommand(id: UUID) {}
    func moveCommand(id: UUID, by offset: Int) {}
    func isPinned(folder: String) -> Bool { false }
    func togglePin(folder: String) {}
    func recordVisit(folder: String) {}
    func clearRecents() {}
}
