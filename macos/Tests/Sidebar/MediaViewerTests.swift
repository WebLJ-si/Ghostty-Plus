import AppKit
import Testing
@testable import Ghostty

@MainActor
struct MediaViewerTests {
    @Test func opensOverTheWindowAndClosesAgain() throws {
        let urls = ["a.png", "b.png"].map { URL(filePath: "/nonexistent/\($0)") }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try #require(window.contentView)

        MediaViewer.show(urls, index: 1, in: window)
        let viewer = try #require(content.subviews.last as? MediaViewer)
        viewer.layoutSubtreeIfNeeded()
        viewer.select(0)
        viewer.select(9)
        viewer.close()
        #expect(content.subviews.isEmpty)
    }
}
