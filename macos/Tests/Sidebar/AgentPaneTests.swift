import Foundation
import Testing
@testable import Ghostty

struct AgentPaneTests {
    @Test func hidesForSlashCommandsAndOverlaysOnly() {
        let needs = AgentPaneModel.needsFullWidth
        #expect(needs("output\n──────\n❯\u{a0}/btw why\n──────"))
        #expect(needs("/btw why\nanswer\nPress Space, Enter, or Escape to dismiss"))
        #expect(!needs("❯ /btw why\nanswer\n──────\n❯\u{a0}\n──────"))
        #expect(!needs("──────\n❯ fix the /tmp path\n──────"))
    }

    @Test func onlyWorkingSubagentsOfTheMatchingSession() {
        func session(_ id: String, parent: String? = nil, done: Bool = false) -> AgentSession {
            AgentSession(id: id, tool: .claude, title: id, parentID: parent, startedAt: .now,
                         finishedAt: done ? .now : nil, lastActivity: .now, events: [])
        }
        let all = [session("a"), session("a1", parent: "a", done: true), session("a11", parent: "a1"),
                   session("a2", parent: "a"), session("b"), session("b1", parent: "b")]
        #expect(AgentPaneModel.subagents(of: all) { $0.id == "a" }.map(\.id) == ["a11", "a2"])
    }
}
