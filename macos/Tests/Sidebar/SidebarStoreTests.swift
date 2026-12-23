import Foundation
import Testing
@testable import Ghostty

struct SidebarStoreTests {
    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: UUID().uuidString)!
    }

    @Test func defaultsWhenNothingStored() {
        let store = SidebarStore(defaults: makeDefaults())
        #expect(store.isVisible)
        #expect(store.panel == .tabs)
        #expect(store.commands.isEmpty)
        #expect(store.pinnedFolders.isEmpty)
        #expect(store.recentFolders.isEmpty)
    }

    @Test func persistenceRoundTrip() {
        let defaults = makeDefaults()
        let store = SidebarStore(defaults: defaults)
        store.isVisible = false
        store.panel = .files
        store.addCommand(name: "Build", command: "make build")
        store.togglePin(folder: "/Users/me/src")
        store.recordVisit(folder: "/Users/me/docs")

        let reloaded = SidebarStore(defaults: defaults)
        #expect(!reloaded.isVisible)
        #expect(reloaded.panel == .files)
        #expect(reloaded.commands.map(\.command) == ["make build"])
        #expect(reloaded.pinnedFolders == ["/Users/me/src"])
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
        #expect(store.pinnedFolders == ["/x/y"])
        #expect(store.isPinned(folder: "/x/y/"))
        store.recordVisit(folder: "/")
        #expect(store.recentFolders == ["/"])
    }

    @Test(arguments: ["relative/path", "", "~/code", "/tmp/bad\npath", "/tmp/tab\tname"])
    func rejectsInvalidPaths(path: String) {
        let store = SidebarStore(defaults: makeDefaults())
        store.togglePin(folder: path)
        store.recordVisit(folder: path)
        #expect(store.pinnedFolders.isEmpty)
        #expect(store.recentFolders.isEmpty)
        #expect(!store.isPinned(folder: path))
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
        #expect(store.commands.isEmpty)
    }

    @Test func blankNameFallsBackToCommand() {
        let store = SidebarStore(defaults: makeDefaults())
        store.addCommand(name: " ", command: "  ls -la  ")
        #expect(store.commands.first?.name == "ls -la")
        #expect(store.commands.first?.command == "ls -la")
    }

    @Test func updateCommandAppliesBlankRules() {
        let store = SidebarStore(defaults: makeDefaults())
        store.addCommand(name: "Build", command: "make")
        var edited = store.commands[0]
        edited.command = "  "
        store.updateCommand(edited)
        #expect(store.commands.first?.command == "make")

        edited.name = ""
        edited.command = "make all"
        store.updateCommand(edited)
        #expect(store.commands.count == 1)
        #expect(store.commands.first?.id == edited.id)
        #expect(store.commands.first?.name == "make all")
    }

    @Test func removeCommandById() {
        let store = SidebarStore(defaults: makeDefaults())
        store.addCommand(name: "A", command: "a")
        store.addCommand(name: "B", command: "b")
        store.removeCommand(id: store.commands[0].id)
        #expect(store.commands.map(\.command) == ["b"])
    }

    @Test func moveCommandClampsToBounds() {
        let store = SidebarStore(defaults: makeDefaults())
        store.addCommand(name: "A", command: "a")
        store.addCommand(name: "B", command: "b")
        store.addCommand(name: "C", command: "c")
        let a = store.commands[0].id
        let c = store.commands[2].id

        store.moveCommand(id: a, by: 10)
        #expect(store.commands.map(\.command) == ["b", "c", "a"])
        store.moveCommand(id: a, by: -10)
        #expect(store.commands.map(\.command) == ["a", "b", "c"])
        store.moveCommand(id: c, by: 1)
        #expect(store.commands.map(\.command) == ["a", "b", "c"])
        store.moveCommand(id: UUID(), by: 1)
        #expect(store.commands.map(\.command) == ["a", "b", "c"])
    }

    @Test func corruptStoredDataFallsBackToEmpty() {
        let defaults = makeDefaults()
        defaults.set(Data("not json".utf8), forKey: "GhosttySidebar.commands")
        defaults.set("bogus", forKey: "GhosttySidebar.pinnedFolders")
        defaults.set("nonsense", forKey: "GhosttySidebar.recentFolders")
        defaults.set("unknown", forKey: "GhosttySidebar.panel")

        let store = SidebarStore(defaults: defaults)
        #expect(store.commands.isEmpty)
        #expect(store.pinnedFolders.isEmpty)
        #expect(store.recentFolders.isEmpty)
        #expect(store.panel == .tabs)
    }

    @Test func corruptPathsAreFilteredOnLoad() {
        let defaults = makeDefaults()
        defaults.set(["/ok", "relative", "/bad\u{7}"], forKey: "GhosttySidebar.recentFolders")
        let store = SidebarStore(defaults: defaults)
        #expect(store.recentFolders == ["/ok"])
    }
}
