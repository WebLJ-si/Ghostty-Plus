import Foundation
import Testing
@testable import Ghostty

struct AgentLayoutTests {
    @Test func styleFollowsCount() {
        #expect(AgentLayout.style(count: 1) == .detailed)
        #expect(AgentLayout.style(count: 3) == .detailed)
        #expect(AgentLayout.style(count: 4) == .compact)
        #expect(AgentLayout.style(count: 8) == .compact)
        #expect(AgentLayout.style(count: 9) == .tiles)
        #expect(AgentLayout.style(count: 20) == .tiles)
    }

    @Test func columnsGrowWithWidth() {
        #expect(AgentLayout.columns(for: .detailed, width: 504) == 1)
        #expect(AgentLayout.columns(for: .compact, width: 224) == 1)
        #expect(AgentLayout.columns(for: .compact, width: 240) == 2)
        #expect(AgentLayout.columns(for: .compact, width: 504) == 4)
        #expect(AgentLayout.columns(for: .compact, width: 0) == 1)
        #expect(AgentLayout.columns(for: .tiles, width: 0) == 1)
    }

    @Test func twentyTilesFitWithoutScrollingAt240Points() {
        let inner: CGFloat = 240 - 16
        let columns = AgentLayout.columns(for: .tiles, width: inner)
        #expect(columns == 5)
        #expect(AgentLayout.tileSide(width: inner, columns: columns) >= AgentLayout.tileMinSide)
        #expect(AgentLayout.tilesHeight(count: 20, width: inner) <= 200)
        #expect(AgentLayout.tilesHeight(count: 0, width: inner) == 0)
    }

    @Test func elapsedUsesMinutesThenHours() {
        #expect(AgentLayout.elapsedText(0) == "0:00")
        #expect(AgentLayout.elapsedText(65.9) == "1:05")
        #expect(AgentLayout.elapsedText(3599) == "59:59")
        #expect(AgentLayout.elapsedText(3600) == "1:00:00")
        #expect(AgentLayout.elapsedText(-4) == "0:00")
    }
}
