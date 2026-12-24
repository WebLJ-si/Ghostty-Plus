import SwiftUI
import UniformTypeIdentifiers

/// Drag-and-drop reordering of sidebar rows. Each list has its own drag type, so rows,
/// pins and text from elsewhere never land in the wrong list.
extension UTType {
    static let sidebarTab = UTType(exportedAs: "com.mitchellh.ghostty.sidebarTab")
    static let sidebarSession = UTType(exportedAs: "com.mitchellh.ghostty.sidebarSession")
}

enum SidebarReorder {
    /// `items` with `item` moved directly before `target`, or to the end when `target` is nil.
    /// Nil when nothing changes or either one is not in the list.
    static func moving<T: Equatable>(_ items: [T], _ item: T, before target: T?) -> [T]? {
        guard item != target, let from = items.firstIndex(of: item) else { return nil }
        var result = items
        result.remove(at: from)
        if let target {
            guard let to = result.firstIndex(of: target) else { return nil }
            result.insert(item, at: to)
        } else {
            result.append(item)
        }
        return result == items ? nil : result
    }

    /// Sessions named in `names` first, in that order; the rest follow in their current order.
    static func ordered(_ sessions: [TmuxSession], by names: [String]) -> [TmuxSession] {
        let rank = Dictionary(names.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return sessions.enumerated()
            .sorted { (rank[$0.element.name] ?? names.count, $0.offset) < (rank[$1.element.name] ?? names.count, $1.offset) }
            .map(\.element)
    }

    fileprivate static func accept(_ providers: [NSItemProvider], type: UTType,
                                   drop: @escaping (String) -> Void) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
            guard let data, let key = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async { drop(key) }
        }
        return true
    }
}

/// Makes a row draggable as `key`. Another row dropped on it goes before it.
/// Not for Buttons: a Button swallows the mouse-down, so the drag never starts.
struct SidebarReorderRow: ViewModifier {
    let type: UTType
    let key: String
    let drop: (String) -> Void

    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if targeted { Capsule().fill(Color.accentColor).frame(height: 2) }
            }
            .onDrag {
                let provider = NSItemProvider()
                let data = Data(key.utf8)
                provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) {
                    $0(data, nil)
                    return nil
                }
                return provider
            }
            .onDrop(of: [type], isTargeted: $targeted) {
                SidebarReorder.accept($0, type: type, drop: drop)
            }
    }
}

/// The space below the last row: dropping here moves a row to the end.
struct SidebarReorderEnd: View {
    let type: UTType
    let drop: (String) -> Void

    @State private var targeted = false

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            if targeted { Capsule().fill(Color.accentColor).frame(height: 2) }
        }
        .frame(height: 24)
        .contentShape(Rectangle())
        .onDrop(of: [type], isTargeted: $targeted) {
            SidebarReorder.accept($0, type: type, drop: drop)
        }
    }
}
