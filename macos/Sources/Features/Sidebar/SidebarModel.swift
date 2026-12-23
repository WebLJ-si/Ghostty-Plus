import AppKit
import Combine

struct SidebarTab: Identifiable, Equatable {
    let id: ObjectIdentifier
    var title: String
    var pwd: String?
    var isSelected: Bool
}

/// Per-window bridge between the sidebar views and the terminal. Views only talk to this.
@MainActor
final class SidebarModel: ObservableObject {
    /// The tabs of this window, in tab bar order.
    @Published var tabs: [SidebarTab] = []
    /// Working directory of the focused terminal, if known.
    @Published var pwd: String?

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
        let newTabs = tabWindows.map { w in
            SidebarTab(
                id: ObjectIdentifier(w),
                title: w.title,
                pwd: (w.windowController as? TerminalController)?.focusedSurface?.pwd,
                isSelected: w == selected
            )
        }
        let newPwd = controller?.focusedSurface?.pwd
        if tabs != newTabs { tabs = newTabs }
        if pwd != newPwd { pwd = newPwd }
    }

    func select(tab: SidebarTab.ID) {
        window(for: tab)?.makeKeyAndOrderFront(nil)
    }

    func close(tab: SidebarTab.ID) {
        (window(for: tab)?.windowController as? TerminalController)?.closeTab(nil)
    }

    /// Open a new tab, optionally starting in `folder`. Defaults to the focused folder, like Cmd+T.
    func newTab(folder: String? = nil) {
        guard let controller, let window = controller.window else { return }
        var config = Ghostty.SurfaceConfiguration()
        config.workingDirectory = folder ?? controller.focusedSurface?.pwd
        _ = TerminalController.newTab(controller.ghostty, from: window, withBaseConfig: config)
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
