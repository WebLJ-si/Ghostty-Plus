import AppKit
import Quartz
import UniformTypeIdentifiers

/// The image, video and PDF files opened from a terminal, in Quick Look.
/// Everything that reaches it is untrusted, so it only ever goes to Quick Look, never to an opener.
@MainActor
final class MediaStore: NSObject, QLPreviewPanelDataSource {
    static let shared = MediaStore()
    private var item: URL?

    // MARK: - Validation

    /// The resolved file when `path` names an existing regular image, video or PDF file, else nil.
    nonisolated static func validated(_ path: String) -> URL? {
        guard path.hasPrefix("/"), !Ghostty.Shell.containsControlCharacters(path) else { return nil }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let ext = url.pathExtension.lowercased()
        // .ts is MPEG video to the system but TypeScript here; SVG can carry script.
        guard !["ts", "mts", "cts", "svg", "svgz"].contains(ext),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let type = UTType(filenameExtension: ext),
              [UTType.image, .movie, .pdf].contains(where: type.conforms(to:)) else { return nil }
        return url
    }

    func preview(_ url: URL) {
        // The file may have changed or gone since it was found.
        guard Self.validated(url.path) != nil, let panel = QLPreviewPanel.shared() else { return NSSound.beep() }
        item = url
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
    }

    // MARK: - QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { item == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { item as NSURL? }
    }
}

/// The app delegate ends every responder chain, so it controls the Quick Look panel for all windows.
extension AppDelegate {
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = MediaStore.shared }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { panel.dataSource = nil }
    }
}
