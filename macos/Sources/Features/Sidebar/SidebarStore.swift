import Foundation

enum PinKind: String, Codable {
    case command, folder
}

/// Pin colors in rotation order. The UI maps each case to a system color.
enum PinColor: String, Codable, CaseIterable {
    case red, orange, yellow, green, teal, blue, pink, gray

    var title: String { rawValue.capitalized }
}

/// A pinned command (`value` is the command text) or folder (`value` is an absolute path).
struct Pin: Identifiable, Codable, Equatable {
    var id = UUID()
    var kind: PinKind
    var name: String
    var value: String
    var color: PinColor
}

enum SidebarPanel: String, CaseIterable {
    case tabs = "Tabs"
    case folders = "Folders"
    case tmux = "Tmux"
    case shortcuts = "Shortcuts"
    case git = "Git"
    case media = "Media"

    var symbol: String {
        switch self {
        case .tabs: "square.on.square"
        case .folders: "folder"
        case .shortcuts: "bolt"
        case .git: "arrow.triangle.branch"
        case .tmux: "square.stack.3d.up"
        case .media: "photo.on.rectangle"
        }
    }
}

/// App-wide sidebar state (shared by every window and tab), persisted in UserDefaults.
final class SidebarStore: ObservableObject {
    static let shared = SidebarStore()
    static let recentLimit = 20
    static let defaultWidth: CGFloat = 240
    static let widthRange: ClosedRange<CGFloat> = 180...520
    /// The terminal never gets narrower than this, whatever the sidebar width.
    static let minTerminalWidth: CGFloat = 300

    private let defaults: UserDefaults

    @Published var isVisible = true {
        didSet { defaults.set(isVisible, forKey: Keys.isVisible) }
    }
    /// Sidebar width in points, within `widthRange`. Changes while dragging are not saved;
    /// `saveWidth()` persists the final value when the drag ends.
    @Published private(set) var width: CGFloat = SidebarStore.defaultWidth
    @Published var panel: SidebarPanel = .tabs {
        didSet { defaults.set(panel.rawValue, forKey: Keys.panel) }
    }
    /// Commands and folders in the order shown in the sidebar.
    @Published private(set) var pins: [Pin] = [] {
        didSet { savePins() }
    }
    /// Index of the last color handed out; the next new pin gets the color after it.
    private var colorCursor = 0 {
        didSet { defaults.set(colorCursor, forKey: Keys.colorCursor) }
    }
    /// Most recent first, no duplicates, at most `recentLimit` entries.
    @Published private(set) var recentFolders: [String] = [] {
        didSet { defaults.set(recentFolders, forKey: Keys.recentFolders) }
    }

    /// tmux session names in the order the user dragged them into.
    @Published var tmuxOrder: [String] = [] {
        didSet { defaults.set(tmuxOrder, forKey: Keys.tmuxOrder) }
    }

    private enum Keys {
        static let isVisible = "GhosttySidebar.isVisible"
        static let panel = "GhosttySidebar.panel"
        static let pins = "GhosttySidebar.pins"
        static let colorCursor = "GhosttySidebar.pinColorCursor"
        static let recentFolders = "GhosttySidebar.recentFolders"
        static let width = "GhosttySidebar.width"
        static let tmuxOrder = "GhosttySidebar.tmuxOrder"
        /// Pre-unification keys, read once by `migrateLegacyPins()` and then removed.
        static let legacyCommands = "GhosttySidebar.commands"
        static let legacyPinnedFolders = "GhosttySidebar.pinnedFolders"
    }

    private struct LegacyCommand: Decodable {
        var name: String
        var command: String
    }

    init(defaults: UserDefaults = .ghostty) {
        self.defaults = defaults
        if defaults.object(forKey: Keys.isVisible) != nil {
            isVisible = defaults.bool(forKey: Keys.isVisible)
        }
        panel = defaults.string(forKey: Keys.panel).flatMap(SidebarPanel.init(rawValue:)) ?? .tabs
        colorCursor = defaults.integer(forKey: Keys.colorCursor)
        tmuxOrder = defaults.stringArray(forKey: Keys.tmuxOrder) ?? []
        if defaults.object(forKey: Keys.width) != nil {
            width = Self.clamped(CGFloat(defaults.double(forKey: Keys.width)))
        }
        if defaults.object(forKey: Keys.pins) != nil {
            let stored = defaults.data(forKey: Keys.pins)
                .flatMap { try? JSONDecoder().decode([Pin].self, from: $0) } ?? []
            pins = stored.compactMap(Self.validated)
        } else {
            migrateLegacyPins()
        }
        recentFolders = Array((defaults.stringArray(forKey: Keys.recentFolders) ?? []).compactMap(Self.normalized)
            .prefix(Self.recentLimit))
    }

    /// Sets the width for the drag in progress. Not saved; call `saveWidth()` when the drag ends.
    /// `limit` is the widest the window allows (terminal minimum taken out); the value is clamped to it.
    func setWidth(_ value: CGFloat, limit: CGFloat = .greatestFiniteMagnitude) {
        width = Self.fit(value, limit: limit)
    }

    func saveWidth() {
        defaults.set(Double(width), forKey: Keys.width)
    }

    func resetWidth() {
        width = Self.defaultWidth
        saveWidth()
    }

    /// Clamps to `widthRange`, then to `limit`. The minimum wins when the window is too narrow.
    static func fit(_ value: CGFloat, limit: CGFloat) -> CGFloat {
        min(max(clamped(value), widthRange.lowerBound), max(widthRange.lowerBound, limit))
    }

    private static func clamped(_ value: CGFloat) -> CGFloat {
        min(max(value, widthRange.lowerBound), widthRange.upperBound)
    }

    /// Pins a command. Blank commands are rejected; a blank name falls back to the command text.
    /// A nil color takes the next one in rotation.
    func addCommand(name: String, command: String, color: PinColor? = nil) {
        guard var pin = Self.validated(Pin(kind: .command, name: name, value: command, color: nextColor))
        else { return }
        pin.color = takeColor(color)
        pins.append(pin)
    }

    /// Replaces the pin with the same id after validating it. Invalid edits are ignored.
    func updatePin(_ pin: Pin) {
        guard let index = pins.firstIndex(where: { $0.id == pin.id }),
              pins[index].kind == pin.kind, let valid = Self.validated(pin) else { return }
        pins[index] = valid
    }

    func remove(id: UUID) {
        pins.removeAll { $0.id == id }
    }

    /// Moves the pin so it ends at `index` in the final list, clamped to the bounds.
    func move(id: UUID, to index: Int) {
        guard let from = pins.firstIndex(where: { $0.id == id }) else { return }
        var updated = pins
        let item = updated.remove(at: from)
        updated.insert(item, at: min(max(index, 0), updated.count))
        pins = updated
    }

    /// Moves the pin by `offset` positions, clamped to the list bounds.
    func move(id: UUID, by offset: Int) {
        guard let from = pins.firstIndex(where: { $0.id == id }) else { return }
        move(id: id, to: from + offset)
    }

    /// Drag-and-drop reorder: places pin `id` directly before pin `target`.
    func move(id: UUID, before target: UUID) {
        guard id != target, let from = pins.firstIndex(where: { $0.id == id }),
              let to = pins.firstIndex(where: { $0.id == target }) else { return }
        move(id: id, to: from < to ? to - 1 : to)
    }

    /// The pin id carried by a drag, if it names a pin in this list. Anything else is not ours.
    func pinID(fromDrop items: [String]) -> UUID? {
        guard let text = items.first, let id = UUID(uuidString: text),
              pins.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// Pins each dropped folder URL (Finder). Files, missing paths and duplicates are skipped.
    /// Returns true when at least one folder was added.
    func pinDroppedFolders(_ urls: [URL]) -> Bool {
        var added = false
        for url in urls where url.isFileURL {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            added = pinFolder(path: url.path) || added
        }
        return added
    }

    /// Color the next new pin will get.
    var nextColor: PinColor {
        PinColor.allCases[colorCursor % PinColor.allCases.count]
    }

    func isPinned(folder: String) -> Bool {
        Self.normalized(folder).map { path in
            pins.contains { $0.kind == .folder && $0.value == path }
        } ?? false
    }

    /// Adds a folder pin unless it is already pinned. Returns true when a pin was added.
    @discardableResult
    func pinFolder(path: String) -> Bool {
        guard let folder = Self.normalized(path), !isPinned(folder: folder) else { return false }
        let name = Self.folderLabel(folder)
        pins.append(Pin(kind: .folder, name: name, value: folder, color: takeColor(nil)))
        return true
    }

    /// Pins the folder if it is not pinned, otherwise unpins it.
    func togglePin(folder: String) {
        guard let path = Self.normalized(folder) else { return }
        if let index = pins.firstIndex(where: { $0.kind == .folder && $0.value == path }) {
            pins.remove(at: index)
        } else {
            pinFolder(path: path)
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

    /// Takes the color for a new pin (the given one, or the next in rotation) and advances the cursor past it.
    private func takeColor(_ chosen: PinColor?) -> PinColor {
        let color = chosen ?? nextColor
        colorCursor = (PinColor.allCases.firstIndex(of: color) ?? 0) + 1
        return color
    }

    /// Pins saved before unification: commands first, then folders, colors in rotation. Runs once.
    private func migrateLegacyPins() {
        let commands = defaults.data(forKey: Keys.legacyCommands)
            .flatMap { try? JSONDecoder().decode([LegacyCommand].self, from: $0) } ?? []
        let folders = (defaults.stringArray(forKey: Keys.legacyPinnedFolders) ?? []).compactMap(Self.normalized)

        var migrated: [Pin] = []
        for command in commands {
            if var pin = Self.validated(Pin(kind: .command, name: command.name, value: command.command, color: nextColor)) {
                pin.color = takeColor(nil)
                migrated.append(pin)
            }
        }
        for folder in folders where !migrated.contains(where: { $0.kind == .folder && $0.value == folder }) {
            migrated.append(Pin(kind: .folder, name: Self.folderLabel(folder), value: folder, color: takeColor(nil)))
        }
        pins = migrated
        defaults.removeObject(forKey: Keys.legacyCommands)
        defaults.removeObject(forKey: Keys.legacyPinnedFolders)
        savePins()
    }

    private func savePins() {
        defaults.set(try? JSONEncoder().encode(pins), forKey: Keys.pins)
    }

    /// The folder's name, or the full path for the root.
    private static func folderLabel(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
    }

    /// Checks a pin before it is stored: trims text, rejects a blank command or an invalid path.
    /// A blank name falls back to the command text or the folder name. Views use it to enable Save.
    static func validated(_ pin: Pin) -> Pin? {
        switch pin.kind {
        case .command:
            let text = pin.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let label = pin.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return Pin(id: pin.id, kind: .command, name: label.isEmpty ? text : label, value: text, color: pin.color)
        case .folder:
            guard let path = normalized(pin.value) else { return nil }
            let label = pin.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return Pin(id: pin.id, kind: .folder, name: label.isEmpty ? folderLabel(path) : label,
                       value: path, color: pin.color)
        }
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
}
