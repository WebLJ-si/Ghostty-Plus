import Testing
@testable import Ghostty

struct GitGraphTests {
    private func record(_ hash: String, _ parents: String, _ refs: String = "") -> String {
        [hash, parents, refs, "a", "0", "s " + hash].joined(separator: "\0") + "\u{1e}\n"
    }

    @Test func mergeOpensAndClosesASecondLane() {
        // m merges b (side branch) into a; both come from r.
        let rows = GitGraph.parse(record("m", "a b", "HEAD -> main, origin/HEAD, tag: v1")
            + record("a", "r") + record("b", "r") + record("r", ""))
        #expect(rows.map(\.column) == [0, 0, 1, 0])
        #expect(rows[0].refs == ["HEAD -> main", "tag: v1"])
        #expect(rows[0].edges.contains(.init(from: 0, to: 1, top: false, color: 1)))
        // Both lanes end in the root commit, which has nothing below it.
        #expect(rows[3].edges.filter(\.top).map(\.from).sorted() == [0])
        let hasBottom = rows[3].edges.contains { !$0.top }
        #expect(!hasBottom)
    }
}
