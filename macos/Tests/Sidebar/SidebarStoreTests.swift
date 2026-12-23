import Foundation
import Testing
@testable import Ghostty

struct SidebarStoreTests {
    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: UUID().uuidString)!
    }

    private func makeTempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Same shape as the pre-unification stored command.
    private struct LegacyCommand: Encodable {
        var id = UUID()
        var name: String
        var command: String
    }

    @Test func defaultsWhenNothingStored() {
        let store = SidebarStore(defaults: makeDefaults())
        #expect(store.isVisible)
        #expect(store.panel == .tabs)
        #expect(store.pins.isEmpty)
        #expect(store.recentFolders.isEmpty)
    }

    @Test func persistenceRoundTrip() {
        let defaults = makeDefaults()
        let store = SidebarStore(defaults: defaults)
        store.isVisible = false
        store.panel = .folders
        store.addCommand(name: "Build", command: "make build")
        store.togglePin(folder: "/Users/me/src")
        store.recordVisit(folder: "/Users/me/docs")

        let reloaded = SidebarStore(defaults: defaults)
        #expect(!reloaded.isVisible)
        #expect(reloaded.panel == .folders)
        #expect(reloaded.pins.map(\.value) == ["make build", "/Users/me/src"])
        #expect(reloaded.pins.map(\.kind) == [.command, .folder])
        #expect(reloaded.pins.map(\.name) == ["Build", "src"])
        #expect(reloaded.recentFolders == ["/Users/me/docs"])
    }

    @Test func recentsMoveToFrontWithoutDuplicates() {
        let store = SidebarStore(defaults: makeDefaults())
        store.recordVisit(folder: "/a")
        store.recordVisit(folder: "/b")
        store.recordVisit(folder: "/a/")
        #expect(store.recentFolders == ["/a", "/b"])
    }

    @Test func recentsAreCapped() {
        let store = SidebarStore(defaults: makeDefaults())
        for i in 0..<(SidebarStore.recentLimit + 5) {
            store.recordVisit(folder: "/dir\(i)")
        }
        #expect(store.recentFolders.count == SidebarStore.recentLimit)
        #expect(store.recentFolders.first == "/dir\(SidebarStore.recentLimit + 4)")
    }

    @Test func clearRecentsEmptiesList() {
        let store = SidebarStore(defaults: makeDefaults())
        store.recordVisit(folder: "/a")
        store.clearRecents()
        #expect(store.recentFolders.isEmpty)
    }

    @Test func trailingSlashesStripped() {
        let store = SidebarStore(defaults: makeDefaults())
        store.togglePin(folder: "/x/y//")
        #expect(store.pins.map(\.value) == ["/x/y"])
        #expect(store.isPinned(folder: "/x/y/"))
        store.recordVisit(folder: "/")
        #expect(store.recentFolders == ["/"])
    }

    @Test(arguments: ["relative/path", "", "~/code", "/tmp/bad\npath", "/tmp/tab\tname"])
    func rejectsInvalidPaths(path: String) {
        let store = SidebarStore(defaults: makeDefaults())
        store.togglePin(folder: path)
        store.recordVisit(folder: path)
        #expect(store.pins.isEmpty)
        #expect(store.recentFolders.isEmpty)
        #expect(!store.isPinned(folder: path))
        #expect(!store.pinFolder(path: path))
    }

    @Test func togglePinAddsAndRemoves() {
        let store = SidebarStore(defaults: makeDefaults())
        store.togglePin(folder: "/a")
        #expect(store.isPinned(folder: "/a"))
        store.togglePin(folder: "/a")
        #expect(!store.isPinned(folder: "/a"))
    }

    @Test func blankCommandsIgnored() {
        let store = SidebarStore(defaults: makeDefaults())
        store.addCommand(name: "x", command: "   ")
        store.addCommand(name: "x", command: "")
        #expect(store.pins.isEmpty)
    }

    @Test func blankNameFallsBackToCommand() {
        let store = SidebarStore(defaults: makeDefaults())
        store.addCommand(name: " ", command: "  ls -la  ")
        #expect(store.pins.first?.name == "ls -la")
        #expect(store.pins.first?.value == "ls -la")
    }

    @Test func updatePinAppliesBlankRules() {
        let store = SidebarStore(defaults: makeDefaults())
        store.addCommand(name: "Build", command: "make")
        var edited = store.pins[0]
        edited.value = "  "
        store.updatePin(edited)
        #expect(store.pins.first?.value == "make")

        edited.name = ""
        edited.value = "make all"
        store.updatePin(edited)
        #expect(store.pins.count == 1)
        #expect(store.pins.first?.id == edited.id)
        #expect(store.pins.first?.name == "make all")
    }

    @Test func updatePinKeepsKindAndRejectsBadPaths() {
        let store = SidebarStore(defaults: makeDefaults())
        store.togglePin(folder: "/a/b")
        var edited = store.pins[0]
        edited.value = "relative"
        store.updatePin(edited)
        #expect(store.pins.first?.value == "/a/b")

        edited.kind = .command
        edited.value = "ls"
        store.updatePin(edited)
        #expect(store.pins.first?.kind == .folder)
    }

    @Test func removePinById() {
        let store = SidebarStore(defaults: makeDefaults())
        store.addCommand(name: "A", command: "a")
        store.addCommand(name: "B", command: "b")
        store.remove(id: store.pins[0].id)
        #expect(store.pins.map(\.value) == ["b"])
    }

    @Test func moveClampsToBounds() {
        let store = SidebarStore(defaults: makeDefaults())
        store.addCommand(name: "A", command: "a")
        store.addCommand(name: "B", command: "b")
        store.addCommand(name: "C", command: "c")
        let a = store.pins[0].id
        let c = store.pins[2].id

        store.move(id: a, by: 10)
        #expect(store.pins.map(\.value) == ["b", "c", "a"])
        store.move(id: a, by: -10)
        #expect(store.pins.map(\.value) == ["a", "b", "c"])
        store.move(id: c, by: 1)
        #expect(store.pins.map(\.value) == ["a", "b", "c"])
        store.move(id: UUID(), by: 1)
        #expect(store.pins.map(\.value) == ["a", "b", "c"])
    }

    @Test func dropReorderPlacesBeforeTarget() {
        let store = SidebarStore(defaults: makeDefaults())
        for value in ["a", "b", "c", "d"] { store.addCommand(name: value, command: value) }
        let ids = store.pins.map(\.id)

        // Moving down: "a" lands before "c", so the list becomes b, a, c, d.
        store.move(id: ids[0], before: ids[2])
        #expect(store.pins.map(\.value) == ["b", "a", "c", "d"])
        // Moving up: "d" lands before "a" (now at index 1).
        store.move(id: ids[3], before: ids[0])
        #expect(store.pins.map(\.value) == ["b", "d", "a", "c"])
        // Dropping onto itself is a no-op.
        store.move(id: ids[1], before: ids[1])
        #expect(store.pins.map(\.value) == ["b", "d", "a", "c"])
    }

    @Test func dropPayloadMustNameAPin() {
        let store = SidebarStore(defaults: makeDefaults())
        store.addCommand(name: "A", command: "a")
        let id = store.pins[0].id
        #expect(store.pinID(fromDrop: [id.uuidString]) == id)
        #expect(store.pinID(fromDrop: [UUID().uuidString]) == nil)
        #expect(store.pinID(fromDrop: ["not a uuid"]) == nil)
        #expect(store.pinID(fromDrop: []) == nil)
    }

    @Test func dropFinderFoldersPinsDirectoriesOnly() throws {
        let store = SidebarStore(defaults: makeDefaults())
        let folder = makeTempDirectory()
        let file = folder.appendingPathComponent("note.txt")
        try Data("x".utf8).write(to: file)
        let missing = folder.appendingPathComponent("missing")

        #expect(!store.pinDroppedFolders([file, missing]))
        #expect(store.pins.isEmpty)

        #expect(store.pinDroppedFolders([folder]))
        #expect(store.pins.map(\.value) == [folder.path])
        // Already pinned: nothing new is added.
        #expect(!store.pinDroppedFolders([folder]))
        #expect(store.pins.count == 1)
    }

    @Test func pinFolderSkipsDuplicates() {
        let store = SidebarStore(defaults: makeDefaults())
        #expect(store.pinFolder(path: "/a"))
        #expect(!store.pinFolder(path: "/a/"))
        #expect(store.pins.count == 1)
    }

    @Test func colorsRotateForNewPins() {
        let store = SidebarStore(defaults: makeDefaults())
        let all = PinColor.allCases
        for i in 0..<(all.count + 2) {
            store.addCommand(name: "c\(i)", command: "c\(i)")
        }
        #expect(store.pins.map(\.color) == all + [all[0], all[1]])
        #expect(store.nextColor == all[2])
    }

    @Test func explicitColorIsKeptAndRotationContinuesFromIt() {
        let store = SidebarStore(defaults: makeDefaults())
        store.addCommand(name: "a", command: "a", color: .teal)
        #expect(store.pins[0].color == .teal)
        #expect(store.nextColor == .blue)
        store.addCommand(name: "b", command: "b")
        #expect(store.pins[1].color == .blue)
    }

    @Test func colorRotationSurvivesReload() {
        let defaults = makeDefaults()
        let store = SidebarStore(defaults: defaults)
        store.addCommand(name: "a", command: "a")
        store.addCommand(name: "b", command: "b")
        let reloaded = SidebarStore(defaults: defaults)
        reloaded.addCommand(name: "c", command: "c")
        #expect(reloaded.pins.map(\.color) == [.red, .orange, .yellow])
    }

    @Test func migratesLegacyCommandsAndFoldersOnce() throws {
        let defaults = makeDefaults()
        let commands = [
            LegacyCommand(name: "Build", command: "make"),
            LegacyCommand(name: "", command: "ls -la"),
        ]
        defaults.set(try JSONEncoder().encode(commands), forKey: "GhosttySidebar.commands")
        defaults.set(["/a/src", "/b/docs"], forKey: "GhosttySidebar.pinnedFolders")

        let store = SidebarStore(defaults: defaults)
        #expect(store.pins.map(\.kind) == [.command, .command, .folder, .folder])
        #expect(store.pins.map(\.value) == ["make", "ls -la", "/a/src", "/b/docs"])
        #expect(store.pins.map(\.name) == ["Build", "ls -la", "src", "docs"])
        #expect(store.pins.map(\.color) == [.red, .orange, .yellow, .green])
        #expect(defaults.object(forKey: "GhosttySidebar.commands") == nil)
        #expect(defaults.object(forKey: "GhosttySidebar.pinnedFolders") == nil)

        // A later launch reads the unified list and does not migrate again.
        store.remove(id: store.pins[0].id)
        let reloaded = SidebarStore(defaults: defaults)
        #expect(reloaded.pins.map(\.value) == ["ls -la", "/a/src", "/b/docs"])
    }

    @Test func legacyKeysIgnoredOnceUnifiedListExists() throws {
        let defaults = makeDefaults()
        let store = SidebarStore(defaults: defaults)
        store.addCommand(name: "new", command: "new")
        defaults.set(try JSONEncoder().encode([LegacyCommand(name: "old", command: "old")]),
                     forKey: "GhosttySidebar.commands")

        let reloaded = SidebarStore(defaults: defaults)
        #expect(reloaded.pins.map(\.value) == ["new"])
    }

    @Test func corruptStoredDataFallsBackToEmpty() {
        let defaults = makeDefaults()
        defaults.set(Data("not json".utf8), forKey: "GhosttySidebar.pins")
        defaults.set("nonsense", forKey: "GhosttySidebar.recentFolders")
        defaults.set("unknown", forKey: "GhosttySidebar.panel")

        let store = SidebarStore(defaults: defaults)
        #expect(store.pins.isEmpty)
        #expect(store.recentFolders.isEmpty)
        #expect(store.panel == .tabs)
    }

    @Test func corruptLegacyDataFallsBackToEmpty() {
        let defaults = makeDefaults()
        defaults.set(Data("not json".utf8), forKey: "GhosttySidebar.commands")
        defaults.set("bogus", forKey: "GhosttySidebar.pinnedFolders")

        let store = SidebarStore(defaults: defaults)
        #expect(store.pins.isEmpty)
    }

    @Test func invalidStoredPinsAreFilteredOnLoad() throws {
        let defaults = makeDefaults()
        let pins = [
            Pin(kind: .folder, name: "bad", value: "relative", color: .red),
            Pin(kind: .command, name: "blank", value: "   ", color: .blue),
            Pin(kind: .folder, name: "", value: "/ok/", color: .green),
        ]
        defaults.set(try JSONEncoder().encode(pins), forKey: "GhosttySidebar.pins")

        let store = SidebarStore(defaults: defaults)
        #expect(store.pins.map(\.value) == ["/ok"])
        #expect(store.pins.first?.name == "ok")
    }

    @Test func corruptPathsAreFilteredOnLoad() {
        let defaults = makeDefaults()
        defaults.set(["/ok", "relative", "/bad\u{7}"], forKey: "GhosttySidebar.recentFolders")
        let store = SidebarStore(defaults: defaults)
        #expect(store.recentFolders == ["/ok"])
    }

    @Test func widthDefaultsAndPersistsOnSave() {
        let defaults = makeDefaults()
        let store = SidebarStore(defaults: defaults)
        #expect(store.width == 240)

        store.setWidth(330)
        #expect(SidebarStore(defaults: defaults).width == 240)

        store.saveWidth()
        #expect(SidebarStore(defaults: defaults).width == 330)
    }

    @Test func widthIsClampedToRange() {
        let store = SidebarStore(defaults: makeDefaults())
        store.setWidth(10)
        #expect(store.width == 180)
        store.setWidth(900)
        #expect(store.width == 520)
    }

    @Test func widthIsClampedToWindowLimit() {
        #expect(SidebarStore.fit(400, limit: 250) == 250)
        // A window too narrow for the minimum still gets the minimum sidebar width.
        #expect(SidebarStore.fit(240, limit: 100) == 180)
        #expect(SidebarStore.fit(240, limit: 1000) == 240)
    }

    @Test func resetRestoresDefaultAndSaves() {
        let defaults = makeDefaults()
        let store = SidebarStore(defaults: defaults)
        store.setWidth(400)
        store.resetWidth()
        #expect(store.width == 240)
        #expect(SidebarStore(defaults: defaults).width == 240)
    }

    @Test func storedWidthOutOfRangeIsClampedOnLoad() {
        let defaults = makeDefaults()
        defaults.set(9999.0, forKey: "GhosttySidebar.width")
        #expect(SidebarStore(defaults: defaults).width == 520)
    }
}
