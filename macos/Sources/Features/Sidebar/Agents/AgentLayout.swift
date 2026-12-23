import CoreGraphics
import Foundation

/// Pure scaling rules for the agent dock. `width` is the usable width inside the dock's padding.
enum AgentLayout {
    enum Style: Equatable {
        case detailed // 1-3 agents: full-width cards with transcript lines
        case compact  // 4-8 agents: grid of cards with one latest line
        case tiles    // 9+ agents: grid of squares with icon and timer only
    }

    static let spacing: CGFloat = 6
    static let compactMinWidth: CGFloat = 110
    static let tileMinSide: CGFloat = 40

    static func style(count: Int) -> Style {
        switch count {
        case ...3: return .detailed
        case 4...8: return .compact
        default: return .tiles
        }
    }

    static func columns(for style: Style, width: CGFloat) -> Int {
        switch style {
        case .detailed: return 1
        case .compact: return max(1, fit(width, minimum: compactMinWidth))
        case .tiles: return max(1, fit(width, minimum: tileMinSide))
        }
    }

    /// Side of one square when `columns` tiles share `width`.
    static func tileSide(width: CGFloat, columns: Int) -> CGFloat {
        (width - CGFloat(columns - 1) * spacing) / CGFloat(columns)
    }

    static func tilesHeight(count: Int, width: CGFloat) -> CGFloat {
        guard count > 0 else { return 0 }
        let columns = columns(for: .tiles, width: width)
        let rows = (count + columns - 1) / columns
        return CGFloat(rows) * tileSide(width: width, columns: columns) + CGFloat(rows - 1) * spacing
    }

    /// m:ss, or h:mm:ss from one hour on. Negative intervals show as 0:00.
    static func elapsedText(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let hours = total / 3600
        let minutes = total % 3600 / 60
        let seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    private static func fit(_ width: CGFloat, minimum: CGFloat) -> Int {
        Int(((width + spacing) / (minimum + spacing)).rounded(.down))
    }
}
