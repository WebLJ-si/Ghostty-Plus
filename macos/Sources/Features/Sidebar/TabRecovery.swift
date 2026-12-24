import AppKit

/// What is needed to reopen one tab. Splits and running programs are not recorded.
struct TabRecord: Codable, Equatable {
    /// Identifies the tab while the app runs.
    var id: String
    /// Tabs with the same value were in the same window.
    var window: String
    var folder: String?
    /// Only a title the user typed.
    var title: String?
    var color: TerminalTabColor = .none
    /// Name of the tmux session the tab was attached to.
    var tmux: String?
}

/// The open tabs and the lost ones. Pure, so it can be tested without windows.
struct TabHistory: Codable, Equatable {
    /// Tabs closing within this many seconds of each other are one loss.
    static let batchGap: TimeInterval = 10

    private(set) var open: [TabRecord] = []
    /// What Restore Closed Tabs brings back.
    private(set) var saved: [TabRecord] = []
    /// The tabs as they were when the current batch began, so dying one by one keeps their order.
    private var base: [TabRecord] = []
    private var gone: Set<String> = []
    private var goneAt = Date.distantPast
    private var changedAt = Date.distantPast

    mutating func update(_ tabs: [TabRecord], at now: Date) {
        guard tabs != open else { return }
        let ids = Set(tabs.map(\.id))
        let closed = open.filter { !ids.contains($0.id) }
        if !closed.isEmpty {
            if now.timeIntervalSince(goneAt) > Self.batchGap { (base, gone) = ([], []) }
            let known = Set(base.map(\.id))
            base += open.filter { !known.contains($0.id) }
            gone.formUnion(closed.map(\.id))
            goneAt = now
            keep(base.filter { gone.contains($0.id) })
        }
        open = tabs
        changedAt = now
    }

    /// Called once at launch: whatever was open when the app last wrote is lost.
    mutating func relaunch() {
        if !open.isEmpty {
            // The app may have died while tabs were still closing.
            let dying = changedAt.timeIntervalSince(goneAt) <= Self.batchGap
            keep((dying ? base.filter { gone.contains($0.id) } : []) + open)
        }
        (open, base, gone, goneAt) = ([], [], [], .distantPast)
    }

    /// A single closed tab never replaces a bigger loss.
    private mutating func keep(_ lost: [TabRecord]) {
        if lost.count >= 2 || saved.count <= 1 { saved = lost }
    }

    /// The lost tabs that are not open again already (for example restored by window-save-state).
    var restorable: [TabRecord] {
        var current = open
        return saved.filter { lost in
            guard let match = current.firstIndex(where: {
                lost.tmux != nil ? $0.tmux == lost.tmux
                    : $0.tmux == nil && $0.folder == lost.folder && $0.title == lost.title && $0.color == lost.color
            }) else { return true }
            current.remove(at: match)
            return false
        }
    }

    mutating func didRestore() {
        (saved, base, gone) = ([], [], [])
    }

    /// Records grouped by window, without tmux tabs whose session is gone.
    static func plan(_ records: [TabRecord], sessions: Set<String>) -> [[TabRecord]] {
        let usable = records.filter { $0.tmux.map(sessions.contains) ?? true }
        var windows: [String] = []
        for record in usable where !windows.contains(record.window) { windows.append(record.window) }
        return windows.map { window in usable.filter { $0.window == window } }
    }

    /// Stored text is only used when it has no control characters.
    static func safe(_ text: String?) -> String? {
        text.flatMap { Ghostty.Shell.containsControlCharacters($0) ? nil : $0 }
    }
}

/// Records the open tabs of every window and reopens lost ones. App-wide, so it works with
/// the sidebar hidden.
@MainActor
final class TabRecovery {
    static let shared = TabRecovery()
    private static let key = "GhosttyTabRecovery"

    private var history = TabHistory()
    /// tmux session by client process id, as of the last read.
    private(set) var tmuxClients: [Int: TmuxSession] = [:]
    private var started = false

    var canRestore: Bool { !history.restorable.isEmpty }

    func start() {
        guard !started else { return }
        started = true
        history = UserDefaults.ghostty.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(TabHistory.self, from: $0) } ?? TabHistory()
        history.relaunch()
        save()
        // shortcut: polls every 2s (plus two tmux calls while a tab shows tmux), upgrade to
        // notifications if this shows up in profiles.
        Task { @MainActor [weak self] in
            while let self {
                await self.record()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Terminal tabs of every window, grouped per window in tab bar order.
    static func windows() -> [[NSWindow]] {
        var seen = Set<ObjectIdentifier>()
        var result: [[NSWindow]] = []
        for controller in TerminalController.all {
            guard let window = controller.window, !seen.contains(ObjectIdentifier(window)) else { continue }
            let group = window.tabbedWindows ?? [window]
            seen.formUnion(group.map(ObjectIdentifier.init))
            // Closed windows can linger in the window list, invisible.
            guard NSApp.isHidden || group.contains(where: { $0.isVisible || $0.isMiniaturized }) else { continue }
            let live = group.filter { ($0.windowController as? TerminalController)?.surfaceTree.isEmpty == false }
            if !live.isEmpty { result.append(live) }
        }
        return result
    }

    private func record() async {
        let usesTmux = Self.windows().joined().contains {
            SidebarModel.describe($0, tmuxClients: [:]).command == "tmux"
        }
        if usesTmux {
            tmuxClients = await Task.detached(priority: .utility) { () -> [Int: TmuxSession] in
                let sessions = Tmux.sessions()
                return Tmux.clients().compactMapValues { id in sessions.first { $0.id == id } }
            }.value
        }

        let tabs = Self.windows().flatMap { group in
            // The tab group outlives its tabs, so it names the window.
            let windowID = group[0].tabGroup.map { ObjectIdentifier($0) } ?? ObjectIdentifier(group[0])
            return group.map { window in
                let terminal = window.windowController as? TerminalController
                let tab = SidebarModel.describe(window, tmuxClients: tmuxClients)
                let id = String(ObjectIdentifier(window).hashValue)
                // A failed tmux read must not forget which session the tab showed.
                let tmux = tab.command == "tmux"
                    ? tab.session?.name ?? history.open.first { $0.id == id }?.tmux
                    : nil
                return TabRecord(
                    id: id,
                    window: String(windowID.hashValue),
                    folder: tab.folder,
                    title: terminal?.titleOverride,
                    color: (window as? TerminalWindow)?.tabColor ?? .none,
                    tmux: tmux)
            }
        }
        let before = history
        history.update(tabs, at: Date())
        if history != before { save() }
    }

    private func save() {
        UserDefaults.ghostty.set(try? JSONEncoder().encode(history), forKey: Self.key)
    }

    /// Reopens the lost tabs in new windows. Nothing but a tmux attach is typed into them.
    func restore(_ ghostty: Ghostty.App) {
        let records = history.restorable
        guard !records.isEmpty else { return }
        history.didRestore()
        save()

        Task { @MainActor in
            let sessions = await Task.detached(priority: .userInitiated) {
                records.contains { $0.tmux != nil } ? Tmux.sessions() : []
            }.value
            let ids = Dictionary(sessions.map { ($0.name, $0.id) }, uniquingKeysWith: { first, _ in first })

            for group in TabHistory.plan(records, sessions: Set(ids.keys)) {
                var previous: NSWindow?
                for record in group {
                    var config = Ghostty.SurfaceConfiguration()
                    var isDirectory: ObjCBool = false
                    if let folder = TabHistory.safe(record.folder), folder.hasPrefix("/"),
                       FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory),
                       isDirectory.boolValue {
                        config.workingDirectory = folder
                    }
                    if let line = record.tmux.flatMap({ ids[$0] }).flatMap(Tmux.attachCommand(id:)) {
                        config.initialInput = line + "\n"
                    }

                    let controller: TerminalController?
                    if let previous {
                        controller = TerminalController.newTab(ghostty, from: previous, withBaseConfig: config)
                    } else {
                        controller = TerminalController.newWindow(ghostty, withBaseConfig: config)
                    }
                    guard let controller, let window = controller.window else { continue }
                    controller.titleOverride = TabHistory.safe(record.title)
                    (window as? TerminalWindow)?.tabColor = record.color
                    // A new window is shown on a later turn; tabs can be added after that.
                    if previous == nil { try? await Task.sleep(for: .milliseconds(100)) }
                    previous = window
                }
            }
        }
    }
}
