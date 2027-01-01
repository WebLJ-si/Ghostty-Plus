import Foundation
import UniformTypeIdentifiers

/// The image, video and PDF files opened from a terminal.
/// Everything that reaches it is untrusted, so it only ever goes to `MediaViewer`, never to an opener.
enum MediaStore {
    // MARK: - Validation

    /// The resolved file when `path` names an existing regular image, video or PDF file, else nil.
    static func validated(_ path: String) -> URL? {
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
}
