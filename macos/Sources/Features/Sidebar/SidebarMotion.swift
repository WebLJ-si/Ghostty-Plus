import SwiftUI

/// Shared sidebar motion. All of it is short and critically damped: no bounce, no looping.
/// Views that honour Reduce Motion use `nil` or `fade` instead.
enum SidebarMotion {
    /// Selection moves and panel switches. Critically damped, so it settles without overshoot.
    static let select = Animation.spring(response: 0.3, dampingFraction: 1)
    /// Groups and disclosure sections opening or closing.
    static let panel = Animation.easeInOut(duration: 0.2)
    /// Hover highlights and the buttons they reveal.
    static let hover = Animation.easeOut(duration: 0.12)
    /// The plain short fade used under Reduce Motion.
    static let fade = Animation.easeOut(duration: 0.15)
    /// Horizontal travel in points for panel switches and sidebar show/hide.
    static let slide: CGFloat = 8
}
