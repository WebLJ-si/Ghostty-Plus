import Testing
@testable import Ghostty

struct SidebarReorderTests {
    @Test func movesBeforeTargetOrToTheEnd() {
        let items = ["a", "b", "c"]
        #expect(SidebarReorder.moving(items, "c", before: "a") == ["c", "a", "b"])
        #expect(SidebarReorder.moving(items, "a", before: "c") == ["b", "a", "c"])
        #expect(SidebarReorder.moving(items, "a", before: nil) == ["b", "c", "a"])
        #expect(SidebarReorder.moving(items, "a", before: "a") == nil)
        #expect(SidebarReorder.moving(items, "a", before: "b") == nil)
        #expect(SidebarReorder.moving(items, "x", before: "a") == nil)
    }

    @Test func savedSessionOrderComesFirst() {
        let sessions = ["new", "b", "other", "a"].map {
            TmuxSession(id: "$\($0)", name: $0, windows: 1, attached: false,
                        created: .distantPast, activity: .distantPast, path: nil, commands: [])
        }
        #expect(SidebarReorder.ordered(sessions, by: ["a", "gone", "b"]).map(\.name) == ["a", "b", "new", "other"])
        #expect(SidebarReorder.ordered(sessions, by: []) == sessions)
    }
}
