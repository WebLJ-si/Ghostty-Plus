import AppKit
import Combine
import GhosttyKit

struct SidebarTab: Identifiable, Equatable {
    let id: ObjectIdentifier
    var title: String
    var pwd: String?
    var isSelected: Bool
    /// True when the tab has a focused terminal surface to split.
    var canSplit: Bool = false
    /// True when the tab already has more than one split.
    var isSplit: Bool = false
    /// The user-assigned tab color, shown as a dot on the row.
    var tabColor: TerminalTabColor = .none
    /// True when a split is zoomed, shown as a glyph on the row.
    var isZoomed: Bool = false
    /// The agent CLI running in the tab, shown as its icon; a folder icon otherwise.
    var agent: AgentTool?
}

/// Split actions offered in the Tabs panel. The first six create splits, the last two act on existing ones.
enum SidebarSplit: CaseIterable {
    case right, left, down, up, threeColumns, grid, equalize, zoom
}

/// The shells offered by the new tab menu.
enum SidebarShells {
    /// The absolute paths listed in /etc/shells text. Comments and blank lines are skipped.
    static func parse(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("/") }
    }

    static var installed: [String] {
        parse((try? String(contentsOfFile: "/etc/shells", encoding: .utf8)) ?? "")
            .filter { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func loginCommand(_ path: String) -> String { "exec \(Tmux.shellQuote(path)) -l" }
}

/// Per-window bridge between the sidebar views and the terminal. Views only talk to this.
@MainActor
final class SidebarModel: ObservableObject {
    /// The tabs of this window, in tab bar order.
    @Published var tabs: [SidebarTab] = []
    /// Working directory of the focused terminal, if known.
    @Published var pwd: String?
    /// Set while the Folders panel is picking the folder for a new tmux session with this name.
    @Published var tmuxPick: String?

    /// tmux session by client process id, re-read while a tab shows tmux.
    private var tmuxClients: [Int: TmuxSession] = [:]
    private var tmuxRead = Date.distantPast

    /// Weak so that a closed window is not kept alive by its sidebar.
    weak var controller: TerminalController?

    private var cancellables = Set<AnyCancellable>()

    init() {
        // shortcut: polls every 0.5s (only while the sidebar is shown) instead of observing each
        // window's title and pwd, upgrade to notifications if this shows up in profiles.
        // The .common mode keeps it running while menus are open or the mouse is held down.
        // The closure holds self weakly and the timer invalidates itself once self is gone.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.refreshIfVisible()
            }
        }
        RunLoop.main.add(timer, forMode: .common)

        // @Published sends its value before it is stored, so hop to the next main-loop turn
        // before reading isVisible. Otherwise refresh would see the old value.
        SidebarStore.shared.$isVisible
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshIfVisible() }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshIfVisible() }
            }
            .store(in: &cancellables)
    }

    /// Refreshes only while the sidebar is shown, so hidden sidebars cost nothing.
    private func refreshIfVisible() {
        if SidebarStore.shared.isVisible { refresh() }
    }

    /// Re-reads the tabs and the focused folder. Publishes only real changes.
    func refresh() {
        guard let window = controller?.window else { return }
        let selected = window.tabGroup?.selectedWindow ?? window
        var hasTmux = false
        let newTabs = tabWindows.map { w in
            let tab = Self.describe(w, tmuxClients: tmuxClients)
            if tab.command == "tmux" { hasTmux = true }
            let terminal = w.windowController as? TerminalController
            return SidebarTab(
                id: ObjectIdentifier(w),
                title: tab.title,
                pwd: tab.folder,
                isSelected: w == selected,
                canSplit: terminal?.focusedSurface != nil,
                isSplit: terminal?.surfaceTree.isSplit ?? false,
                tabColor: (w as? TerminalWindow)?.tabColor ?? .none,
                isZoomed: terminal?.surfaceTree.isZoomed ?? false,
                agent: tab.agent
            )
        }
        let newPwd = controller?.focusedSurface?.pwd
        if tabs != newTabs { tabs = newTabs }
        if pwd != newPwd { pwd = newPwd }
        if hasTmux { readTmux() }
    }

    /// How a tab is named everywhere: sidebar, Dock menu and tab recovery.
    static func describe(_ window: NSWindow, tmuxClients: [Int: TmuxSession])
        -> (title: String, folder: String?, agent: AgentTool?, command: String, session: TmuxSession?) {
        let terminal = window.windowController as? TerminalController
        let view = terminal?.focusedSurface
        let pid = view?.surfaceModel?.foregroundPID.map { Int($0) }
        let command = pid.flatMap(Self.processName) ?? ""
        let session = command == "tmux" ? pid.flatMap { tmuxClients[$0] } : nil
        var agent = view.flatMap(AgentTool.running(in:))
        var title = window.title
        if let session {
            agent = TabLabel.program(session.command).flatMap(AgentTool.init(rawValue:))
            title = session.label
        } else if let agent {
            title = TabLabel.make(command: agent.rawValue, paneTitle: view?.title ?? "",
                                  sessionName: nil, folder: view?.pwd)
        } else if TabLabel.shells.contains(command), command != "tmux", let pwd = view?.pwd {
            title = TabLabel.make(command: command, paneTitle: "", sessionName: nil, folder: pwd)
        }
        // A name the user gave the tab always wins.
        if terminal?.titleOverride != nil { title = window.title }
        return (title, session?.path ?? view?.pwd, agent, command, session)
    }

    /// Reads off the main thread, at most every 2 seconds. The next refresh uses the result.
    private func readTmux() {
        guard -tmuxRead.timeIntervalSinceNow >= 2 else { return }
        tmuxRead = Date()
        Task { @MainActor [weak self] in
            let clients = await Task.detached(priority: .utility) { () -> [Int: TmuxSession] in
                let sessions = Tmux.sessions()
                return Tmux.clients().compactMapValues { id in sessions.first { $0.id == id } }
            }.value
            self?.tmuxClients = clients
        }
    }

    private static func processName(_ pid: Int) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(Int32(truncatingIfNeeded: pid), &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return (String(cString: buffer) as NSString).lastPathComponent
    }

    /// Starts a tmux session in a new tab, optionally in `folder`. False when that is not possible.
    func newTmuxSession(name: String, folder: String? = nil) -> Bool {
        guard let line = Tmux.newSessionCommand(name: name, folder: folder) else { return false }
        return newTab(running: line, folder: folder)
    }

    func select(tab: SidebarTab.ID) {
        window(for: tab)?.makeKeyAndOrderFront(nil)
    }

    /// The drag key of a tab row.
    static func dragKey(_ tab: SidebarTab.ID) -> String { String(tab.hashValue) }

    /// Moves the native window tab dragged as `key` before `target`, or to the end when nil.
    /// The selected tab stays selected. Keys of other windows' tabs are ignored.
    func moveTab(dragKey key: String, before target: SidebarTab.ID?) {
        let windows = tabWindows
        let ids = windows.map(ObjectIdentifier.init)
        guard let tabGroup = controller?.window?.tabGroup, let selected = tabGroup.selectedWindow,
              let id = ids.first(where: { Self.dragKey($0) == key }),
              let order = SidebarReorder.moving(ids, id, before: target),
              let from = ids.firstIndex(of: id), let to = order.firstIndex(of: id) else { return }

        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        if windows[from] != selected {
            tabGroup.removeWindow(windows[from])
            windows[to].addTabbedWindowSafely(windows[from], ordered: to < from ? .below : .above)
        } else {
            // Removing the selected tab makes AppKit briefly show a neighbor (and glitches the
            // macOS 26 titlebar tabs), so move the tabs it passes to its other side instead.
            let passed = to < from ? windows[to..<from].reversed() : Array(windows[(from + 1)...to])
            for window in passed {
                tabGroup.removeWindow(window)
                selected.addTabbedWindowSafely(window, ordered: to < from ? .above : .below)
            }
        }
        selected.makeKeyAndOrderFront(nil)
        NSAnimationContext.endGrouping()

        controller?.relabelTabs()
        refresh()
    }

    func close(tab: SidebarTab.ID) {
        (window(for: tab)?.windowController as? TerminalController)?.closeTab(nil)
    }

    /// Same prompt as Change Tab Title in the tab bar menu.
    func rename(tab: SidebarTab.ID) {
        (window(for: tab)?.windowController as? BaseTerminalController)?.promptTabTitle()
    }

    func setColor(_ color: TerminalTabColor, tab: SidebarTab.ID) {
        (window(for: tab) as? TerminalWindow)?.tabColor = color
    }

    func moveToNewWindow(tab: SidebarTab.ID) {
        window(for: tab)?.moveTabToNewWindow(nil)
    }

    func closeOtherTabs(tab: SidebarTab.ID) {
        (window(for: tab)?.windowController as? TerminalController)?.closeOtherTabs(nil)
    }

    /// Open a new tab, optionally starting in `folder`. Defaults to the focused folder, like Cmd+T.
    func newTab(folder: String? = nil) {
        guard let controller, let window = controller.window else { return }
        var config = Ghostty.SurfaceConfiguration()
        config.workingDirectory = folder ?? controller.focusedSurface?.pwd
        _ = TerminalController.newTab(controller.ghostty, from: window, withBaseConfig: config)
    }

    /// Open a new tab whose shell runs `line` at once (for example a tmux attach). False if the line is unsafe.
    @discardableResult
    func newTab(running line: String, folder: String? = nil) -> Bool {
        guard let controller, let window = controller.window,
              !Ghostty.Shell.containsControlCharacters(line) else { return false }
        var config = Ghostty.SurfaceConfiguration()
        config.workingDirectory = folder
        config.initialInput = line + "\n"
        _ = TerminalController.newTab(controller.ghostty, from: window, withBaseConfig: config)
        return true
    }

    /// Type `command` into the focused terminal and press Return (only typed, not run, if busy).
    func run(command: String) {
        // Control characters would act as keys (Ctrl-C, Return) even inside a pinned command.
        guard !command.isEmpty, !Ghostty.Shell.containsControlCharacters(command),
              let view = inputSurface, let surface = view.surfaceModel else { return }
        // A busy or unknown shell gets the command typed but not run. That is the safe default:
        // the user presses Return themselves rather than running it blindly.
        let idle = isIdle(view)
        // Clear a half-typed line first, otherwise the command is appended to it and run.
        if idle { clearPromptLine(surface) }
        surface.sendText(command)
        if idle {
            surface.sendKeyEvent(Ghostty.Input.KeyEvent(key: .enter))
        }
        Ghostty.moveFocus(to: view)
    }

    /// True only when the shell is at its prompt. cursorIsAtPrompt works without shell
    /// integration and regardless of confirm-close-surface. needsConfirmQuit keeps `always`
    /// and read-only surfaces counted as busy.
    private func isIdle(_ view: Ghostty.SurfaceView) -> Bool {
        view.cursorIsAtPrompt && !view.needsConfirmQuit
    }

    /// Ctrl-U clears whatever half-typed line is already at the prompt.
    private func clearPromptLine(_ surface: Ghostty.Surface) {
        surface.sendKeyEvent(Ghostty.Input.KeyEvent(key: .u, mods: .ctrl, unshiftedCodepoint: 0x75))
    }

    /// `cd` the focused terminal into `folder` (opens a new tab instead if it is busy).
    func changeDirectory(to folder: String) {
        guard !Ghostty.Shell.containsControlCharacters(folder),
              let view = inputSurface, let surface = view.surfaceModel else { return }
        // A busy or unknown shell opens a new tab instead of receiving keystrokes.
        if !isIdle(view) {
            newTab(folder: folder)
            return
        }
        clearPromptLine(surface)
        surface.sendText("cd -- " + Ghostty.Shell.quote(folder))
        surface.sendKeyEvent(Ghostty.Input.KeyEvent(key: .enter))
        Ghostty.moveFocus(to: view)
    }

    /// Insert the shell-escaped `path` at the cursor without running anything.
    func insert(path: String) {
        guard !Ghostty.Shell.containsControlCharacters(path),
              let view = inputSurface, let surface = view.surfaceModel else { return }
        surface.sendText(Ghostty.Shell.escape(path) + " ")
        Ghostty.moveFocus(to: view)
    }

    /// Applies a split action to the focused surface of `tab` (or of this window's tab when nil).
    /// Selects that tab first, then gives keyboard focus back to the terminal.
    func split(_ action: SidebarSplit, in tab: SidebarTab.ID? = nil) {
        let terminal: TerminalController?
        if let tab {
            select(tab: tab)
            terminal = window(for: tab)?.windowController as? TerminalController
        } else {
            terminal = controller
        }
        guard let terminal, let origin = terminal.focusedSurface else { return }

        var last = origin
        // Splits use the same inherited config as Ghostty's own split action, so new panes keep the cwd.
        func add(_ from: Ghostty.SurfaceView, _ direction: SplitTree<Ghostty.SurfaceView>.NewDirection) -> Ghostty.SurfaceView? {
            guard let raw = from.surface else { return nil }
            let config = Ghostty.SurfaceConfiguration(from: ghostty_surface_inherited_config(raw, GHOSTTY_SURFACE_CONTEXT_SPLIT))
            let view = terminal.newSplit(at: from, direction: direction, baseConfig: config)
            if let view { last = view }
            return view
        }

        switch action {
        case .right: _ = add(origin, .right)
        case .left: _ = add(origin, .left)
        case .down: _ = add(origin, .down)
        case .up: _ = add(origin, .up)
        case .threeColumns:
            // Each new column is split from the previous one, so the order is deterministic.
            if let second = add(origin, .right) { _ = add(second, .right) }
            terminal.equalizeSplits(terminal)
        case .grid:
            // Two columns from the origin, then a second row under each of them.
            let right = add(origin, .right)
            _ = add(origin, .down)
            if let right { _ = add(right, .down) }
            terminal.equalizeSplits(terminal)
        case .equalize:
            terminal.equalizeSplits(terminal)
        case .zoom:
            terminal.splitZoom(terminal)
        }

        Ghostty.moveFocus(to: last)
    }

    /// Gives keyboard focus back to the terminal, for when a sidebar form closes.
    func focusTerminal() {
        guard let view = inputSurface else { return }
        Ghostty.moveFocus(to: view)
    }

    /// The focused surface, if its process is still running.
    private var inputSurface: Ghostty.SurfaceView? {
        guard let view = controller?.focusedSurface, !view.processExited else { return nil }
        return view
    }

    private var tabWindows: [NSWindow] {
        guard let window = controller?.window else { return [] }
        return window.tabbedWindows ?? [window]
    }

    private func window(for id: SidebarTab.ID) -> NSWindow? {
        tabWindows.first { ObjectIdentifier($0) == id }
    }
}
