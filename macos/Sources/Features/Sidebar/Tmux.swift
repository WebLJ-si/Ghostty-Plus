import Foundation

struct TmuxSession: Identifiable, Equatable {
    /// tmux session id such as "$3". Always target sessions by this, never by name.
    let id: String
    var name: String
    var windows: Int
    var attached: Bool
    var created: Date
    var activity: Date
    /// Working directory of the active pane.
    var path: String?
    /// Commands running in the session's panes, without duplicates.
    var commands: [String]
}

/// Talks to the user's tmux server. All calls block, so run them off the main thread.
enum Tmux {
    /// Path of the tmux binary, or nil when tmux is not installed.
    static var executable: String? { nil }
    /// All sessions, newest activity first. Empty when there is no server.
    static func sessions() -> [TmuxSession] { [] }
    /// Ends the session. Returns false when tmux refuses.
    static func kill(id: String) -> Bool { false }
    /// Shell line (without newline) that attaches the current terminal to the session.
    static func attachCommand(id: String) -> String? { nil }
    /// Shell line that starts a new session, optionally with a name.
    static func newSessionCommand(name: String) -> String? { nil }
}
