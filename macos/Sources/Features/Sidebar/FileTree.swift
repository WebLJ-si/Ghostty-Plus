import Foundation

/// One entry of a folder listing.
struct FileEntry: Identifiable, Equatable, Sendable {
    var id: String { path }
    let path: String
    let name: String
    /// True for real folders. Packages such as `.app` count as files.
    let isDirectory: Bool
}

/// Reads one folder. Pure and synchronous, so callers run it off the main thread.
enum FileTree {
    /// Folders show at most this many entries; the rest are only counted.
    static let entryLimit = 500

    struct Listing: Equatable, Sendable {
        let entries: [FileEntry]
        /// Entries past `entryLimit` that are not shown.
        let hiddenCount: Int
    }

    struct Unreadable: Error {}

    /// Folders first, then files, each in localized standard order.
    static func list(_ folder: String, showHidden: Bool) throws -> Listing {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: folder, isDirectory: true),
                includingPropertiesForKeys: Array(keys),
                options: showHidden ? [] : [.skipsHiddenFiles])
        } catch {
            throw Unreadable()
        }
        let entries = urls.map { url -> FileEntry in
            // Symlinks resolve here, so a link to a folder is expandable. Expanding is user-initiated.
            let values = try? url.resourceValues(forKeys: keys)
            let isFolder = values?.isDirectory == true && values?.isPackage != true
            return FileEntry(path: url.path, name: url.lastPathComponent, isDirectory: isFolder)
        }
        .sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return Listing(entries: Array(entries.prefix(entryLimit)),
                       hiddenCount: max(0, entries.count - entryLimit))
    }
}

/// Lazy, expandable folder tree for the Files panel. Children load on first expand.
@MainActor
final class FileExplorer: ObservableObject {
    enum LoadState: Sendable {
        case loading
        case loaded(FileTree.Listing)
        case unreadable
    }

    struct Row: Identifiable {
        enum Kind {
            case entry(FileEntry, expanded: Bool)
            case loading
            case unreadable
            case more(Int)
        }

        let id: String
        let depth: Int
        let kind: Kind
    }

    @Published private(set) var root: String
    @Published private(set) var expanded: Set<String> = []
    @Published private(set) var states: [String: LoadState] = [:]
    @Published var showHidden = false {
        didSet { if oldValue != showHidden { refresh() } }
    }

    /// Bumped on every re-root or refresh so late results from older loads are dropped.
    private var generation = 0
    /// Last folder passed to `follow`, or nil if nothing was ever followed.
    private var lastFollowed: String?

    init(root: String = NSHomeDirectory()) {
        self.root = root
        load(root)
    }

    /// Visible rows, depth-first. Only open folders contribute children.
    var rows: [Row] {
        var out: [Row] = []
        appendChildren(of: root, depth: 0, into: &out)
        return out
    }

    /// Follows the terminal's folder. Re-roots only when the value is new, so a manual
    /// "Parent" browse is not undone. `nil` falls back to home only if nothing was followed yet.
    func follow(_ path: String?) {
        guard let target = path ?? (lastFollowed == nil ? NSHomeDirectory() : nil),
              target != lastFollowed else { return }
        lastFollowed = target
        browse(target)
    }

    /// Re-roots the tree without touching the terminal (used by the Parent button).
    func browse(_ path: String) {
        generation += 1
        root = path
        expanded = []
        states = [:]
        load(path)
    }

    /// Expanding always reloads; collapsing drops the folder's cached state.
    func toggle(_ path: String) {
        if expanded.remove(path) != nil {
            states[path] = nil
        } else {
            expanded.insert(path)
            load(path)
        }
    }

    /// Reloads the root and every open folder. Keeps what is open and drops collapsed folders.
    func refresh() {
        generation += 1
        let open = expanded.union([root])
        states = states.filter { open.contains($0.key) }
        for path in open { load(path) }
    }

    private func appendChildren(of path: String, depth: Int, into out: inout [Row]) {
        switch states[path] {
        case nil, .loading?:
            out.append(Row(id: "loading:" + path, depth: depth, kind: .loading))
        case .unreadable?:
            out.append(Row(id: "unreadable:" + path, depth: depth, kind: .unreadable))
        case .loaded(let listing)?:
            for entry in listing.entries {
                let isOpen = entry.isDirectory && expanded.contains(entry.path)
                out.append(Row(id: entry.path, depth: depth, kind: .entry(entry, expanded: isOpen)))
                if isOpen { appendChildren(of: entry.path, depth: depth + 1, into: &out) }
            }
            if listing.hiddenCount > 0 {
                out.append(Row(id: "more:" + path, depth: depth, kind: .more(listing.hiddenCount)))
            }
        }
    }

    private func load(_ path: String) {
        // Keep an existing listing visible while a refresh runs.
        if case .loaded? = states[path] {} else { states[path] = .loading }
        let gen = generation
        let hidden = showHidden
        Task.detached {
            let state: LoadState = (try? FileTree.list(path, showHidden: hidden))
                .map { .loaded($0) } ?? .unreadable
            await self.finish(path, generation: gen, state: state)
        }
    }

    private func finish(_ path: String, generation gen: Int, state: LoadState) {
        // Drop results for a stale generation or a folder that was collapsed while loading.
        guard gen == generation, path == root || expanded.contains(path) else { return }
        states[path] = state
    }
}
