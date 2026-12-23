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

    @Test func unreadableFolderThrows() throws {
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
