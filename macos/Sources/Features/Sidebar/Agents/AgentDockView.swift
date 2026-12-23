import SwiftUI

/// Bottom of the sidebar: one square per agent. Takes no space while there are none.
struct AgentDockView: View {
    @ObservedObject var monitor: AgentMonitor

    var body: some View { EmptyView() }
}
