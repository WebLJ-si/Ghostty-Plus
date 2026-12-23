import Foundation

/// Saved shortcuts, persisted in UserDefaults. Input values are kept in memory only.
final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()

    private let defaults: UserDefaults

    @Published private(set) var shortcuts: [Shortcut] = []
    /// Last values used per shortcut. Never persisted: they may be sensitive.
    private var lastValues: [Shortcut.ID: [String: String]] = [:]

    private enum Keys {
        static let shortcuts = "GhosttySidebar.shortcuts"
        static let seeded = "GhosttySidebar.shortcutsSeeded"
    }

    /// Starter examples, added on first launch only. Once seeded, deleted ones are never re-added.
    static var starters: [Shortcut] {
        [
            Shortcut(name: "Git commit", template: "git commit -m {{message}}"),
            Shortcut(name: "Find in files", template: "grep -rn {{text}} {{folder:folder=.}}"),
        ]
    }

    init(defaults: UserDefaults = .ghostty) {
        self.defaults = defaults
        if defaults.bool(forKey: Keys.seeded) {
            shortcuts = defaults.data(forKey: Keys.shortcuts)
                .flatMap { try? JSONDecoder().decode([Shortcut].self, from: $0) } ?? []
        } else {
            defaults.set(true, forKey: Keys.seeded)
            shortcuts = Self.starters
            save()
        }
    }

    /// False, with no change, when the template is blank or not a single clean line.
    /// A blank name falls back to the template text.
    @discardableResult
    func add(name: String, template: String) -> Bool {
        guard let shortcut = Self.make(id: UUID(), name: name, template: template) else { return false }
        shortcuts.append(shortcut)
        save()
        return true
    }

    @discardableResult
    func update(_ shortcut: Shortcut) -> Bool {
        guard let index = shortcuts.firstIndex(where: { $0.id == shortcut.id }),
              let updated = Self.make(id: shortcut.id, name: shortcut.name, template: shortcut.template) else { return false }
        shortcuts[index] = updated
        save()
        return true
    }

    func remove(id: Shortcut.ID) {
        shortcuts.removeAll { $0.id == id }
        lastValues[id] = nil
        save()
    }

    /// Moves the shortcut by `offset` positions, clamped to the list bounds.
    func move(id: Shortcut.ID, by offset: Int) {
        guard let index = shortcuts.firstIndex(where: { $0.id == id }) else { return }
        var updated = shortcuts
        let item = updated.remove(at: index)
        updated.insert(item, at: min(max(index + offset, 0), updated.count))
        shortcuts = updated
        save()
    }

    func duplicate(id: Shortcut.ID) {
        guard let index = shortcuts.firstIndex(where: { $0.id == id }) else { return }
        let original = shortcuts[index]
        shortcuts.insert(Shortcut(name: original.name + " copy", template: original.template), at: index + 1)
        save()
    }

    func remember(_ values: [String: String], for id: Shortcut.ID) {
        lastValues[id] = values
    }

    /// Remembered values where present, otherwise each input's default (or empty).
    func initialValues(for shortcut: Shortcut) -> [String: String] {
        var values = Dictionary(uniqueKeysWithValues: ShortcutTemplate.inputs(in: shortcut.template)
            .map { ($0.name, $0.defaultValue ?? "") })
        values.merge(lastValues[shortcut.id] ?? [:]) { _, remembered in remembered }
        return values
    }

    static func isValidTemplate(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !Ghostty.Shell.containsControlCharacters(trimmed)
    }

    private static func make(id: UUID, name: String, template: String) -> Shortcut? {
        guard isValidTemplate(template) else { return nil }
        let text = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return Shortcut(id: id, name: label.isEmpty ? text : label, template: text)
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(shortcuts), forKey: Keys.shortcuts)
    }
}
