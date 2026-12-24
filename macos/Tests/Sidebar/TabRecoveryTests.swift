import Foundation
import Testing
@testable import Ghostty

struct TabRecoveryTests {
    private func tab(_ id: String, window: String = "w", tmux: String? = nil) -> TabRecord {
        TabRecord(id: id, window: window, folder: "/\(id)", tmux: tmux)
    }

    private let start = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test func allTabsDyingAtOnceAreKept() {
        var history = TabHistory()
        let tabs = [tab("a"), tab("b", tmux: "main"), tab("c", window: "x")]
        history.update(tabs, at: at(0))
        history.update([], at: at(2))
        history.update([], at: at(60))
        #expect(history.restorable == tabs)
    }

    @Test func tabsDyingOneByOneKeepTheirOrder() {
        var history = TabHistory()
        let tabs = [tab("a"), tab("b"), tab("c")]
        history.update(tabs, at: at(0))
        history.update([tab("a"), tab("c")], at: at(2))
        history.update([tab("c")], at: at(4))
        history.update([], at: at(6))
        #expect(history.restorable == tabs)

        // Opening and closing one tab later does not replace the loss.
        history.update([tab("d")], at: at(100))
        history.update([], at: at(102))
        #expect(history.restorable == tabs)
    }

    @Test func survivesRelaunchAfterACrash() throws {
        var history = TabHistory()
        let tabs = [tab("a"), tab("b"), tab("c")]
        history.update(tabs, at: at(0))
        history.update([tab("b"), tab("c")], at: at(2))
        var reloaded = try JSONDecoder().decode(TabHistory.self, from: JSONEncoder().encode(history))
        reloaded.relaunch()
        #expect(reloaded.restorable == tabs)
        reloaded.relaunch()
        #expect(reloaded.restorable == tabs)
        reloaded.didRestore()
        #expect(reloaded.restorable.isEmpty)
    }

    @Test func skipsTabsAlreadyOpenAndGoneSessions() {
        var history = TabHistory()
        history.update([tab("a"), tab("b", tmux: "main")], at: at(0))
        history.relaunch()
        history.update([TabRecord(id: "new", window: "n", folder: "/a")], at: at(100))
        #expect(history.restorable == [tab("b", tmux: "main")])

        let records = [tab("a"), tab("b", window: "x", tmux: "gone"), tab("c", tmux: "main")]
        #expect(TabHistory.plan(records, sessions: ["main"]) == [[tab("a"), tab("c", tmux: "main")]])
        #expect(TabHistory.safe("ok") == "ok")
        #expect(TabHistory.safe("a\nrm") == nil)
    }
}
