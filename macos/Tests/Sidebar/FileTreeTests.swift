import Foundation
import Testing
@testable import Ghostty

struct FileTreeTests {
    /// Creates an empty temp folder. The caller removes it.
    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func touch(_ url: URL) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
    }

    @Test func foldersComeFirstInLocalizedStandardOrder() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Zeta"), withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("beta"), withIntermediateDirectories: false)
        touch(dir.appendingPathComponent("file10.txt"))
        touch(dir.appendingPathComponent("file2.txt"))

        let entries = try FileTree.list(dir.path, showHidden: false).entries
        #expect(entries.map(\.name) == ["beta", "Zeta", "file2.txt", "file10.txt"])
        #expect(entries.map(\.isDirectory) == [true, true, false, false])
    }

    @Test func hiddenFilesAreOnlyListedWhenAsked() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        touch(dir.appendingPathComponent(".secret"))
        touch(dir.appendingPathComponent("visible"))

        #expect(try FileTree.list(dir.path, showHidden: false).entries.map(\.name) == ["visible"])
        #expect(try FileTree.list(dir.path, showHidden: true).entries.count == 2)
    }

    @Test func listingIsCappedAndCountsTheRest() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for i in 0..<(FileTree.entryLimit + 3) {
            touch(dir.appendingPathComponent(String(format: "f%04d", i)))
        }

        let listing = try FileTree.list(dir.path, showHidden: false)
        #expect(listing.entries.count == FileTree.entryLimit)
        #expect(listing.hiddenCount == 3)
    }

    // Root can read every folder, so the permission check cannot fail there.
    @Test(.enabled(if: geteuid() != 0)) func unreadableFolderThrows() throws {
        let dir = try makeTempDir()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: dir.path)

        #expect(throws: FileTree.Unreadable.self) {
            try FileTree.list(dir.path, showHidden: false)
        }
    }

    @Test func missingFolderThrows() {
        #expect(throws: FileTree.Unreadable.self) {
            try FileTree.list("/nonexistent-\(UUID().uuidString)", showHidden: false)
        }
    }
}

@MainActor
struct FileExplorerTests {
    /// Creates an empty temp folder. The caller removes it.
    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func touch(_ url: URL) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
    }

    /// Polls until `condition` holds, so tests wait for loads to settle instead of sleeping a fixed time.
    private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !condition() {
            if clock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    private func isLoaded(_ explorer: FileExplorer, _ path: String) -> Bool {
        if case .loaded? = explorer.states[path] { return true }
        return false
    }

    /// Full path of a visible entry with this name, if it is shown.
    private func entryPath(_ explorer: FileExplorer, named name: String) -> String? {
        for row in explorer.rows {
            if case let .entry(entry, _) = row.kind, entry.name == name { return entry.path }
        }
        return nil
    }

    private func isShown(_ explorer: FileExplorer, _ name: String) -> Bool {
        entryPath(explorer, named: name) != nil
    }

    @Test func expandLoadsChildrenAndCollapseDropsListing() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: false)
        touch(dir.appendingPathComponent("sub/child.txt"))

        let explorer = FileExplorer(root: dir.path)
        #expect(await waitUntil { self.isShown(explorer, "sub") })
        let sub = try #require(entryPath(explorer, named: "sub"))

        explorer.toggle(sub)
        #expect(await waitUntil { self.isLoaded(explorer, sub) })
        #expect(isShown(explorer, "child.txt"))

        explorer.toggle(sub)
        #expect(explorer.states[sub] == nil)
        #expect(!isShown(explorer, "child.txt"))
    }

    @Test func collapseDuringLoadThenRefreshDoesNotSpin() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: false)

        let explorer = FileExplorer(root: dir.path)
        #expect(await waitUntil { self.isShown(explorer, "sub") })
        let sub = try #require(entryPath(explorer, named: "sub"))

        explorer.toggle(sub)
        explorer.toggle(sub)
        explorer.refresh()
        #expect(explorer.states[sub] == nil)

        explorer.toggle(sub)
        #expect(await waitUntil { self.isLoaded(explorer, sub) })
    }

    @Test func reopenedFolderShowsFreshListing() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: false)

        let explorer = FileExplorer(root: dir.path)
        #expect(await waitUntil { self.isShown(explorer, "sub") })
        let sub = try #require(entryPath(explorer, named: "sub"))

        explorer.toggle(sub)
        #expect(await waitUntil { self.isLoaded(explorer, sub) })
        explorer.toggle(sub)
        touch(dir.appendingPathComponent("sub/added.txt"))

        explorer.toggle(sub)
        #expect(await waitUntil { self.isShown(explorer, "added.txt") })
    }

    @Test func refreshPicksUpNewEntriesInRoot() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let explorer = FileExplorer(root: dir.path)
        #expect(await waitUntil { self.isLoaded(explorer, dir.path) })
        touch(dir.appendingPathComponent("new.txt"))

        explorer.refresh()
        #expect(await waitUntil { self.isShown(explorer, "new.txt") })
    }

    @Test func followReRootsOnlyWhenTheValueChanges() async throws {
        let a = try makeTempDir(), b = try makeTempDir(), c = try makeTempDir()
        defer { [a, b, c].forEach { try? FileManager.default.removeItem(at: $0) } }

        let explorer = FileExplorer(root: a.path)
        explorer.follow(b.path)
        #expect(explorer.root == b.path)
        #expect(await waitUntil { self.isLoaded(explorer, b.path) })

        // A manual Parent browse must survive a repeated value from the terminal.
        explorer.browse(c.path)
        explorer.follow(b.path)
        #expect(explorer.root == c.path)
        #expect(await waitUntil { self.isLoaded(explorer, c.path) })

        // nil after something was followed changes nothing.
        explorer.follow(nil)
        #expect(explorer.root == c.path)

        explorer.follow(a.path)
        #expect(explorer.root == a.path)
        #expect(await waitUntil { self.isLoaded(explorer, a.path) })
    }

    @Test func followFallsBackToHomeOnlyBeforeAnythingWasFollowed() async throws {
        let a = try makeTempDir(), c = try makeTempDir()
        defer { [a, c].forEach { try? FileManager.default.removeItem(at: $0) } }

        let explorer = FileExplorer(root: a.path)
        explorer.follow(nil)
        #expect(explorer.root == NSHomeDirectory())

        explorer.follow(c.path)
        #expect(explorer.root == c.path)
        explorer.browse(a.path)

        explorer.follow(nil)
        #expect(explorer.root == a.path)
        #expect(await waitUntil { self.isLoaded(explorer, a.path) })
    }
}
