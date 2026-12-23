import AppKit
import Combine

/// One app-wide poller of the agent tools' session files.
@MainActor
final class AgentMonitor: ObservableObject {
    static let shared = AgentMonitor()
    /// How long a fully stopped group stays (greyed out) before it disappears.
    nonisolated static let lingerAfterStop: TimeInterval = 45
    static let pollInterval: TimeInterval = 1.5

    /// Parents before their subagents.
    @Published var sessions: [AgentSession] = []

    private let providers: [AgentProvider] = [ClaudeProvider(), CodexProvider(), AntigravityProvider()]
    private var watchers = 0
    private var timer: Timer?
    /// Only one poll runs at a time; a tick that arrives meanwhile is skipped.
    private var polling = false

    /// Views call these from onAppear / onDisappear; polling runs only while someone is watching.
    func subscribe() {
        watchers += 1
        guard timer == nil else { return }
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    func unsubscribe() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        guard watchers > 0, !polling, NSApp.occlusionState.contains(.visible) else { return }
        polling = true
        let providers = self.providers
        Task {
            let found = await Task.detached(priority: .utility) { () -> [AgentSession] in
                let now = Date()
                return AgentMonitor.ordered(providers.flatMap { $0.sessions(now: now) })
            }.value
            polling = false
            if found != sessions { sessions = found }
        }
    }

    /// Each session followed by its subagents, depth first. A session whose parent is not listed is a root.
    nonisolated static func ordered(_ all: [AgentSession]) -> [AgentSession] {
        let ids = Set(all.map(\.id))
        var out: [AgentSession] = []
        var placed = Set<String>()
        func place(_ session: AgentSession) {
            guard placed.insert(session.id).inserted else { return }
            out.append(session)
            for child in all where child.parentID == session.id { place(child) }
        }
        for session in all where session.parentID.map({ !ids.contains($0) }) ?? true {
            place(session)
        }
        return out
    }
}
