import AppKit
import Quartz
import UniformTypeIdentifiers

/// Media shown by terminal programs (`ghostty-show`) or Cmd-clicked in a terminal, newest first.
/// Everything that reaches this list is untrusted, so it only ever goes to Quick Look, never to an opener.
@MainActor
final class MediaStore: NSObject, ObservableObject, QLPreviewPanelDataSource {
    static let shared = MediaStore()
    static let limit = 100
    private static let key = "GhosttySidebar.media"

    @Published private(set) var items: [URL] = [] {
        didSet { UserDefaults.ghostty.set(items.map(\.path), forKey: Self.key) }
    }
    private var watcher: DispatchSourceFileSystemObject?

    private override init() {
        super.init()
        items = (UserDefaults.ghostty.stringArray(forKey: Self.key) ?? []).compactMap(Self.validated)
    }

    // MARK: - Validation and files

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

    nonisolated static var inbox: URL {
        URL.applicationSupportDirectory.appending(path: "Ghostty+/Media Inbox", directoryHint: .isDirectory)
    }

    /// Consumes the entries `ghostty-show` left in `folder` (each holds one absolute path), oldest first.
    /// Entries are removed whether or not they are accepted. Dot files are still being written.
    nonisolated static func drain(_ folder: URL) -> [URL] {
        let manager = FileManager.default
        let entries = ((try? manager.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? [])
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
            .sorted { $0.1 < $1.1 }
        return entries.compactMap { entry, _ in
            // attributesOfItem does not follow links, and reading a FIFO would block.
            guard let attributes = try? manager.attributesOfItem(atPath: entry.path) else { return nil }
            let type = attributes[.type] as? FileAttributeType
            guard type != .typeDirectory else { return nil }
            defer { try? manager.removeItem(at: entry) }
            guard type == .typeRegular, (attributes[.size] as? Int ?? .max) <= 4096,
                  let path = try? String(contentsOf: entry, encoding: .utf8) else { return nil }
            return validated(path)
        }
    }

    /// Copies `source` into `folder` under a name that is not taken ("a.png", "a 2.png", ...).
    /// copyItem refuses to replace a file, so nothing is ever overwritten.
    @discardableResult
    nonisolated static func copy(_ source: URL, into folder: URL) throws -> URL {
        let base = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        var number = 1
        while true {
            var name = number == 1 ? base : "\(base) \(number)"
            if !ext.isEmpty { name += ".\(ext)" }
            let destination = folder.appending(path: name)
            do {
                try FileManager.default.copyItem(at: source, to: destination)
                return destination
            } catch CocoaError.fileWriteFileExists where number < 1000 {
                number += 1
            }
        }
    }

    // MARK: - List

    /// Watches the inbox for as long as the app runs.
    func start() {
        guard watcher == nil else { return }
        try? FileManager.default.createDirectory(
            at: Self.inbox, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(Self.inbox.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.receive() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
        receive()
    }

    private func receive() {
        let urls = Self.drain(Self.inbox)
        guard !urls.isEmpty else { return }
        urls.forEach(add)
        // Changing the panel does not move keyboard focus, so the terminal keeps it.
        SidebarStore.shared.panel = .media
        SidebarStore.shared.isVisible = true
    }

    func add(_ url: URL) {
        items = Array(([url] + items.filter { $0 != url }).prefix(Self.limit))
        reloadPreview()
    }

    func remove(_ url: URL) {
        items.removeAll { $0 == url }
        reloadPreview()
    }

    // MARK: - Actions

    func preview(_ url: URL) {
        // The file may have changed or gone since it was listed.
        guard Self.validated(url.path) != nil else {
            NSSound.beep()
            remove(url)
            return
        }
        guard let index = items.firstIndex(of: url), let panel = QLPreviewPanel.shared() else { return }
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
        panel.currentPreviewItemIndex = index
    }

    func saveToDownloads(_ url: URL) {
        Task.detached(priority: .userInitiated) {
            do {
                let saved = try Self.copy(url, into: .downloadsDirectory)
                // Bounces the Downloads stack in the Dock.
                DistributedNotificationCenter.default().post(
                    name: .init("com.apple.DownloadFileFinished"), object: saved.path)
                await MainActor.run {
                    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
                        .announcement: "Saved \(saved.lastPathComponent) to Downloads",
                        .priority: NSAccessibilityPriorityLevel.high.rawValue,
                    ])
                }
            } catch {
                await MainActor.run { _ = NSAlert(error: error).runModal() }
            }
        }
    }

    private func reloadPreview() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
              panel.isVisible else { return }
        panel.reloadData()
    }

    // MARK: - QLPreviewPanelDataSource

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { items.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { items.indices.contains(index) ? items[index] as NSURL : nil }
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
