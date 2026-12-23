import Foundation
import Combine

/// One app-wide poller of the agent tools' session files.
@MainActor
final class AgentMonitor: ObservableObject {
    static let shared = AgentMonitor()
    /// How long a fully stopped group stays (greyed out) before it disappears.
    nonisolated static let lingerAfterStop: TimeInterval = 45

    /// Parents before their subagents.
    @Published var sessions: [AgentSession] = []

    /// Views call these from onAppear / onDisappear; polling runs only while someone is watching.
    func subscribe() {}
    func unsubscribe() {}
}
