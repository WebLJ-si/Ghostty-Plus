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

    @Test func drainsNotesAndRemovesThem() throws {
        let image = try file("a.png")
        let inbox = folder.appending(path: "inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let notes = ["good": image.path, "bad": "/etc/hosts", "huge": String(repeating: "/a", count: 4000),
                     ".partial": image.path]
        for (name, text) in notes {
            try text.write(to: inbox.appending(path: name), atomically: false, encoding: .utf8)
        }
        try FileManager.default.createSymbolicLink(
            at: inbox.appending(path: "link"), withDestinationURL: inbox.appending(path: ".partial"))

        #expect(MediaStore.drain(inbox).map(\.path) == [image.path])
        #expect(try FileManager.default.contentsOfDirectory(atPath: inbox.path) == [".partial"])
    }

    @Test func copyNeverOverwrites() throws {
        let source = try file("a.png", "new")
        let target = folder.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try "old".write(to: target.appending(path: "a.png"), atomically: true, encoding: .utf8)

        #expect(try MediaStore.copy(source, into: target).lastPathComponent == "a 2.png")
        #expect(try MediaStore.copy(source, into: target).lastPathComponent == "a 3.png")
        #expect(try String(contentsOf: target.appending(path: "a.png"), encoding: .utf8) == "old")
    }
}
