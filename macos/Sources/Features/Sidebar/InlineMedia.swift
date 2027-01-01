import AppKit
import GhosttyKit
import QuickLookThumbnailing

/// ghostty+ inline-media: makes the pictures the terminal renderer draws between lines.
/// Paths come from terminal output, so they are untrusted: they pass `MediaStore.validated`
/// and are only ever thumbnailed or shown in `MediaViewer`.
enum InlineMedia {
    static func start() {
        ghostty_inline_media_set_callbacks(
            { path, cached in InlineMedia.load(String(cString: path), cached: cached) },
            { paths, count, index in
                // The strings are only valid during this call.
                let list = (0..<count).compactMap { paths?[$0].map { String(cString: $0) } }
                InlineMedia.open(list, index: index)
            })
    }

    /// Serial, so `decoded` needs no lock.
    private static let queue = DispatchQueue(label: "ghostty.inline-media", qos: .userInitiated)
    /// Modification date of each file when it was last decoded.
    private static var decoded: [String: Date] = [:]

    /// Called on a render thread; must not block.
    private static func load(_ path: String, cached: Bool) {
        queue.async {
            guard let url = MediaStore.validated(path) else { return fail(path) }
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if cached, decoded[path] == modified { return }
            decoded[path] = modified
            let request = QLThumbnailGenerator.Request(
                fileAt: url, size: CGSize(width: 800, height: 600), scale: 1,
                representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { thumbnail, _ in
                guard let image = thumbnail?.cgImage, let pixels = rgba(image) else { return fail(path) }
                pixels.withUnsafeBufferPointer {
                    ghostty_inline_media_complete(path, $0.baseAddress, UInt32(image.width), UInt32(image.height))
                }
                DispatchQueue.main.async(execute: redraw)
            }
        }
    }

    private static func fail(_ path: String) {
        ghostty_inline_media_complete(path, nil, 0, 0)
    }

    /// Opaque RGBA8 pixels; transparency is flattened onto white.
    static func rgba(_ image: CGImage) -> [UInt8]? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    private static func redraw() {
        for window in NSApp.windows {
            guard let controller = window.windowController as? BaseTerminalController else { continue }
            for view in controller.surfaceTree {
                if let surface = view.surface { ghostty_surface_refresh(surface) }
            }
        }
    }

    private static func open(_ paths: [String], index: Int) {
        DispatchQueue.main.async {
            guard paths.indices.contains(index), let clicked = MediaStore.validated(paths[index])
            else { return NSSound.beep() }
            let urls = paths.compactMap { MediaStore.validated($0) }
            MediaViewer.show(urls, index: urls.firstIndex(of: clicked) ?? 0)
        }
    }
}
