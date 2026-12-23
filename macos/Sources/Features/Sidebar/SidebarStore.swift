import Foundation

struct PinnedCommand: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var command: String
}

enum SidebarPanel: String, CaseIterable {
    case tabs = "Tabs"
    case folders = "Folders"
    case shortcuts = "Shortcuts"
    case git = "Git"

    var symbol: String {
        switch self {
        case .tabs: "square.on.square"
        case .folders: "folder"
        case .shortcuts: "bolt"
        case .git: "arrow.triangle.branch"
        }
    }
}

/// App-wide sidebar state (shared by every window and tab), persisted in UserDefaults.
final class SidebarStore: ObservableObject {
    static let shared = SidebarStore()
    static let recentLimit = 20

    private let defaults: UserDefaults

    @Published var isVisible = true {
        didSet { defaults.set(isVisible, forKey: Keys.isVisible) }
    }
    @Published var panel: SidebarPanel = .tabs {
        didSet { defaults.set(panel.rawValue, forKey: Keys.panel) }
    }
    @Published private(set) var commands: [PinnedCommand] = [] {
        didSet { defaults.set(try? JSONEncoder().encode(commands), forKey: Keys.commands) }
    }
    @Published private(set) var pinnedFolders: [String] = [] {
        didSet { defaults.set(pinnedFolders, forKey: Keys.pinnedFolders) }
    }
    /// Most recent first, no duplicates, at most `recentLimit` entries.
    @Published private(set) var recentFolders: [String] = [] {
        didSet { defaults.set(recentFolders, forKey: Keys.recentFolders) }
    }

    private enum Keys {
        static let isVisible = "GhosttySidebar.isVisible"
        static let panel = "GhosttySidebar.panel"
        static let commands = "GhosttySidebar.commands"
        static let pinnedFolders = "GhosttySidebar.pinnedFolders"
        static let recentFolders = "GhosttySidebar.recentFolders"
    }

    init(defaults: UserDefaults = .ghostty) {
        self.defaults = defaults
        if defaults.object(forKey: Keys.isVisible) != nil {
            isVisible = defaults.bool(forKey: Keys.isVisible)
        }
        panel = defaults.string(forKey: Keys.panel).flatMap(SidebarPanel.init(rawValue:)) ?? .tabs
        commands = defaults.data(forKey: Keys.commands)
            .flatMap { try? JSONDecoder().decode([PinnedCommand].self, from: $0) } ?? []
        pinnedFolders = (defaults.stringArray(forKey: Keys.pinnedFolders) ?? []).compactMap(Self.normalized)
        recentFolders = Array((defaults.stringArray(forKey: Keys.recentFolders) ?? []).compactMap(Self.normalized)
            .prefix(Self.recentLimit))
    }

    /// Ignores blank commands. A blank name falls back to the command text.
    func addCommand(name: String, command: String) {
        guard let (name, command) = Self.sanitized(name: name, command: command) else { return }
        commands.append(PinnedCommand(name: name, command: command))
    }

    func updateCommand(_ command: PinnedCommand) {
        guard let index = commands.firstIndex(where: { $0.id == command.id }),
              let (name, text) = Self.sanitized(name: command.name, command: command.command) else { return }
        commands[index] = PinnedCommand(id: command.id, name: name, command: text)
    }

    func removeCommand(id: UUID) {
        commands.removeAll { $0.id == id }
    }

    /// Moves the command by `offset` positions, clamped to the list bounds.
    func moveCommand(id: UUID, by offset: Int) {
        guard let index = commands.firstIndex(where: { $0.id == id }) else { return }
        var updated = commands
        let item = updated.remove(at: index)
        let target = min(max(index + offset, 0), updated.count)
        updated.insert(item, at: target)
        commands = updated
    }

    func isPinned(folder: String) -> Bool {
        Self.normalized(folder).map(pinnedFolders.contains) ?? false
    }

    func togglePin(folder: String) {
        guard let path = Self.normalized(folder) else { return }
        if let index = pinnedFolders.firstIndex(of: path) {
            pinnedFolders.remove(at: index)
        } else {
            pinnedFolders.append(path)
        }
    }

    func recordVisit(folder: String) {
        guard let path = Self.normalized(folder) else { return }
        var updated = recentFolders.filter { $0 != path }
        updated.insert(path, at: 0)
        recentFolders = Array(updated.prefix(Self.recentLimit))
    }

    func clearRecents() {
        recentFolders = []
    }

    /// Absolute paths without control characters, trailing slashes removed (except "/").
    private static func normalized(_ path: String) -> String? {
        guard path.hasPrefix("/"), !Ghostty.Shell.containsControlCharacters(path) else { return nil }
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }

    /// Trims both fields. Returns nil for a blank command; a blank name falls back to the command.
    private static func sanitized(name: String, command: String) -> (String, String)? {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (label.isEmpty ? text : label, text)
    }
}
