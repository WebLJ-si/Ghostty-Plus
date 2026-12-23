import Foundation

enum AgentTool: String, CaseIterable {
    case claude, codex, antigravity
}

struct AgentEvent: Identifiable, Equatable {
    enum Kind: Equatable {
        case text      // the agent said something
        case tool      // it ran a tool
        case commit    // it made a git commit
        case message   // it talked to another agent (spawn, send, report back)
    }
    /// Stable across polls, so the UI can animate only what is new.
    let id: String
    let kind: Kind
    /// One short line, already trimmed (at most 200 characters).
    let text: String
    let date: Date
}

struct AgentSession: Identifiable, Equatable {
    let id: String
    let tool: AgentTool
    var title: String
    var cwd: String?
    /// Id of the session that spawned this one, if it is a subagent.
    var parentID: String?
    var startedAt: Date
    /// Set once the agent has stopped working; the timer freezes here.
    var finishedAt: Date?
    var lastActivity: Date
    /// Oldest first, at most 12.
    var events: [AgentEvent]
    /// Root Claude sessions only: the process, and the tmux pane ("%13") if it runs in one.
    var pid: Int?
    var tmuxPane: String?

    var isWorking: Bool { finishedAt == nil }
}

/// Reads one tool's local session files. Called off the main thread.
protocol AgentProvider {
    /// Every session that belongs in the sidebar now: working ones, plus stopped ones whose
    /// group is still working or stopped less than `AgentMonitor.lingerAfterStop` ago.
    func sessions(now: Date) -> [AgentSession]
}
