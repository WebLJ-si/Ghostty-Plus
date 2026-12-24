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
}
