import AppKit
import Combine
import GhosttyKit

/// Per window: which agents belong to the focused terminal, and whether the pane should step aside.
@MainActor
final class AgentPaneModel: ObservableObject {
    @Published private(set) var agents: [AgentSession] = []

    private weak var controller: TerminalController?
    private var timer: Timer?
    /// Agents on screen when the user closed the pane; it returns when a new one starts.
    private var dismissed: Set<String> = []
    private var tmuxPane: String?
    private var askingTmux = false

    init(controller: TerminalController?) {
        self.controller = controller
    }

    /// The agent CLI in front of this terminal, for the tab icon.
    static func tool(in view: Ghostty.SurfaceView) -> AgentTool? {
        let foreground = view.surfaceModel?.foregroundPID.flatMap(process)
        if let foreground {
            // Claude Code's binary is named after its version, so look at the whole path.
            if foreground.path.contains("/claude") { return .claude }
            if foreground.name.hasPrefix("codex") { return .codex }
            if foreground.name == "agy" { return .antigravity }
        }
        // Behind tmux only the title tells: Claude Code puts a star or a spinner in front.
        if view.title.hasPrefix("✳") || view.title.hasPrefix("⠂") || view.title.hasPrefix("⠐") { return .claude }
        return nil
    }

    func start() {
        guard timer == nil else { return }
        AgentMonitor.shared.subscribe()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        guard timer != nil else { return }
        AgentMonitor.shared.unsubscribe()
        timer?.invalidate()
        timer = nil
    }

    func dismiss() {
        dismissed = Set(agents.map(\.id))
        agents = []
    }

    private func refresh() {
        // Background tabs keep their last state and cost nothing.
        guard let window = controller?.window, window.occlusionState.contains(.visible) else { return }
        var found = workingAgents()
        if !found.isEmpty, dismissed.isSuperset(of: found.map(\.id)) { found = [] }
        if !found.isEmpty, let screen = controller?.focusedSurface?.cachedVisibleContents.get(),
           Self.needsFullWidth(screen: screen) { found = [] }
        if found != agents { agents = found }
    }

    private func workingAgents() -> [AgentSession] {
        let sessions = AgentMonitor.shared.sessions
        guard !sessions.isEmpty, let view = controller?.focusedSurface,
              let surface = view.surfaceModel, let tty = surface.ttyName else { return [] }
        let device = Self.device(tty)
        let foreground = surface.foregroundPID.flatMap(Self.process)
        if foreground?.name == "tmux", let path = foreground?.path { askTmux(path: path, tty: tty) } else { tmuxPane = nil }

        return Self.subagents(of: sessions) { root in
            switch root.tool {
            case .claude:
                if let pane = tmuxPane { return root.tmuxPane == pane }
                return root.pid.flatMap(Self.process)?.device == device
            // Codex and Antigravity files carry no pid: match the CLI in front and its folder.
            case .codex:
                return foreground?.name.hasPrefix("codex") == true && root.cwd == view.pwd
            case .antigravity:
                return foreground?.name == "agy" && root.cwd == view.pwd
            }
        }
    }

    /// Working descendants of the matching root sessions (the root itself is the terminal).
    nonisolated static func subagents(of sessions: [AgentSession], where matches: (AgentSession) -> Bool) -> [AgentSession] {
        var family = Set(sessions.filter { $0.parentID == nil && matches($0) }.map(\.id))
        // `sessions` lists parents before children.
        return sessions.filter { session in
            guard let parent = session.parentID, family.contains(parent) else { return false }
            family.insert(session.id)
            return session.isWorking
        }
    }

    /// True while Claude Code shows something that wants the full width: a slash command being
    /// typed in its input box, or an overlay such as the `/btw` answer.
    nonisolated static func needsFullWidth(screen: String) -> Bool {
        var previous = ""
        for raw in screen.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.replacingOccurrences(of: "\u{a0}", with: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " │"))
            // The rule above tells the input box apart from commands echoed in the scrollback.
            if previous.contains("───"), line.hasPrefix("❯ /") || line.hasPrefix("> /") { return true }
            if line.contains("Esc"), line.hasSuffix("to dismiss") { return true }
            previous = line
        }
        return false
    }

    private static func device(_ tty: String) -> dev_t? {
        var info = stat()
        return stat(tty, &info) == 0 ? info.st_rdev : nil
    }

    private static func process(_ pid: Int) -> (name: String, path: String, device: dev_t)? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(truncatingIfNeeded: pid)]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(Int32(truncatingIfNeeded: pid), &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(cString: buffer) : ""
        return ((path as NSString).lastPathComponent, path, info.kp_eproc.e_tdev)
    }

    /// Asks tmux which pane the client on `tty` is showing. The answer is used on a later tick.
    private func askTmux(path: String, tty: String) {
        guard !askingTmux else { return }
        askingTmux = true
        Task {
            let pane = await Task.detached(priority: .utility) { () -> String? in
                let process = Process()
                let pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = ["list-clients", "-F", "#{client_tty} #{pane_id}"]
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return nil }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let prefix = tty + " "
                let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
                guard let line = lines.first(where: { $0.hasPrefix(prefix) }) else { return nil }
                return String(line.dropFirst(prefix.count))
            }.value
            tmuxPane = pane
            askingTmux = false
        }
    }
}
