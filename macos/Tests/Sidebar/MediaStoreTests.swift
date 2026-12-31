import Foundation
import Testing
@testable import Ghostty

struct MediaStoreTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "media-\(UUID().uuidString)", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func file(_ name: String, _ text: String = "x") throws -> URL {
        let url = folder.appending(path: name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func acceptsOnlyRegularMediaFiles() throws {
        for name in ["a.png", "b.JPG", "c.mp4", "d.mov", "e.pdf"] {
            #expect(MediaStore.validated(try file(name).path) != nil, "\(name)")
        }
        for name in ["a.txt", "b.sh", "c.command", "d.ts", "e.svg", "f.app", "noextension"] {
            #expect(MediaStore.validated(try file(name).path) == nil, "\(name)")
        }
        let directory = folder.appending(path: "dir.png")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(MediaStore.validated(directory.path) == nil)
        #expect(MediaStore.validated(folder.appending(path: "missing.png").path) == nil)
        #expect(MediaStore.validated("a.png") == nil)
        #expect(MediaStore.validated(folder.path + "/a.png\n") == nil)
    }

    /// A link is judged by what it points at.
    @Test func resolvesLinks() throws {
        let link = folder.appending(path: "link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: try file("secret.txt"))
        #expect(MediaStore.validated(link.path) == nil)
    }
}
