import SwiftUI

/// One commit of the history graph with the lines that cross its row.
struct GitGraphRow: Identifiable, Equatable {
    /// From lane `from` to lane `to`, in the top or bottom half of the row.
    struct Edge: Equatable {
        let from: Int
        let to: Int
        let top: Bool
        let color: Int
    }

    let id: String
    let refs: [String]
    let author: String
    let date: Date
    let subject: String
    var column = 0
    var color = 0
    var edges: [Edge] = []
}

enum GitGraph {
    static let limit = 200

    /// History of every branch and tag, newest first. Empty when it cannot be read.
    static func read(root: String) -> [GitGraphRow] {
        // Signature checking could start a program named in the repository's own config.
        let output = GitRepo.run([
            "-c", "log.showSignature=false", "log", "--all", "--topo-order", "--no-show-signature",
            "-n", "\(limit)", "--format=%H%x00%P%x00%D%x00%an%x00%at%x00%s%x1e",
        ], in: root).text
        return output.map(parse) ?? []
    }

    static func parse(_ output: String) -> [GitGraphRow] {
        var lanes: [String?] = []
        var rows: [GitGraphRow] = []
        for record in output.split(separator: "\u{1e}") {
            let f = record.drop(while: \.isNewline).split(separator: "\0", omittingEmptySubsequences: false)
            guard f.count == 6 else { continue }
            var row = GitGraphRow(
                id: String(f[0]),
                refs: f[2].components(separatedBy: ", ").filter { !$0.isEmpty && !$0.hasSuffix("/HEAD") },
                author: String(f[3]),
                date: Date(timeIntervalSince1970: TimeInterval(f[4]) ?? 0),
                subject: String(f[5]))
            place(&row, parents: f[1].split(separator: " ").map(String.init), lanes: &lanes)
            rows.append(row)
        }
        return rows
    }

    /// A lane holds the hash it is waiting for. The commit takes the first lane that waits for it.
    private static func place(_ row: inout GitGraphRow, parents: [String], lanes: inout [String?]) {
        func free() -> Int {
            if let index = lanes.firstIndex(of: nil) { return index }
            lanes.append(nil)
            return lanes.count - 1
        }
        let waiting = lanes.firstIndex(of: row.id)
        let column = waiting ?? free()
        row.column = column
        row.color = column

        for (lane, hash) in lanes.enumerated() where hash != nil {
            if hash == row.id {
                row.edges.append(.init(from: lane, to: column, top: true, color: lane))
                lanes[lane] = nil
            } else {
                row.edges.append(.init(from: lane, to: lane, top: true, color: lane))
                row.edges.append(.init(from: lane, to: lane, top: false, color: lane))
            }
        }
        for (index, parent) in parents.enumerated() {
            let lane: Int
            if let existing = lanes.firstIndex(of: parent) {
                lane = existing
            } else {
                lane = index == 0 ? column : free()
                lanes[lane] = parent
            }
            row.edges.append(.init(from: column, to: lane, top: false, color: index == 0 ? column : lane))
        }
    }
}

/// The history rows: coloured lanes, branch and tag labels, then the subject.
struct GitGraphList: View {
    let rows: [GitGraphRow]
    let onRun: (String) -> Void

    private static let lane: CGFloat = 11
    private static let height: CGFloat = 26
    /// Lanes past this are drawn on the last one so the subject stays readable.
    private static let maxLanes = 8
    private static let colors: [Color] = [.blue, .orange, .green, .pink, .teal, .purple, .red, .brown]

    var body: some View {
        let lanes = min(Self.maxLanes, 1 + (rows.flatMap { $0.edges.flatMap { [$0.from, $0.to] } }.max() ?? 0))
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                HStack(spacing: 4) {
                    graph(row).frame(width: CGFloat(lanes) * Self.lane, height: Self.height)
                    ForEach(row.refs.prefix(2), id: \.self) { ref in label(ref, color: row.color) }
                    Text(row.subject).font(.caption).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .help("\(row.id.prefix(8)) · \(row.author) · \(row.date.formatted())\n\(row.refs.joined(separator: ", "))\n\(row.subject)")
                .contextMenu {
                    Button("Show Commit") { onRun("git show \(row.id)") }
                    Button("Copy Hash") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(row.id, forType: .string)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(row.subject), \(row.author), \(row.refs.joined(separator: ", "))")
            }
        }
    }

    private func label(_ ref: String, color: Int) -> some View {
        var name = ref.replacingOccurrences(of: "HEAD -> ", with: "").replacingOccurrences(of: "tag: ", with: "")
        if name.count > 16 { name = name.prefix(7) + "…" + name.suffix(8) }
        return Text(name)
            .font(.system(size: 9, weight: ref.hasPrefix("HEAD") ? .bold : .medium))
            .lineLimit(1)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(Self.colors[color % Self.colors.count].opacity(0.22)))
    }

    private func graph(_ row: GitGraphRow) -> some View {
        Canvas { context, size in
            func x(_ lane: Int) -> CGFloat { CGFloat(min(lane, Self.maxLanes - 1)) * Self.lane + Self.lane / 2 }
            let mid = size.height / 2
            for edge in row.edges {
                let start = CGPoint(x: x(edge.from), y: edge.top ? 0 : mid)
                let end = CGPoint(x: x(edge.to), y: edge.top ? mid : size.height)
                var path = Path()
                path.move(to: start)
                path.addCurve(to: end,
                              control1: CGPoint(x: start.x, y: (start.y + end.y) / 2),
                              control2: CGPoint(x: end.x, y: (start.y + end.y) / 2))
                context.stroke(path, with: .color(Self.colors[edge.color % Self.colors.count]), lineWidth: 1.6)
            }
            let dot = CGRect(x: x(row.column) - 3.5, y: mid - 3.5, width: 7, height: 7)
            context.fill(Path(ellipseIn: dot), with: .color(Self.colors[row.color % Self.colors.count]))
        }
        .accessibilityHidden(true)
    }
}
