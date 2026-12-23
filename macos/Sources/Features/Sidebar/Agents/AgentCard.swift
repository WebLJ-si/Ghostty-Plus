import SwiftUI

/// One agent in the pane. Tapping it opens the detail popover with every event.
struct AgentCard: View {
    let session: AgentSession
    let style: AgentLayout.Style
    var side: CGFloat = 40
    var subagent = false
    var linked = false
    /// Take all the height offered and show the whole recent transcript.
    var fills = false
    /// The session whose detail popover is open. Owned by the dock so a re-layout cannot close it.
    @Binding var selected: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // One-shot flashes. Each is set without animation to its rest value, then animated in the next pass.
    @State private var glyphOn = false
    @State private var ringOn = false
    @State private var ring: CGFloat = 1
    @State private var bubbleOn = false
    @State private var bubble: CGFloat = 1
    @State private var pulse: CGFloat = 0
    @State private var linkOn = false
    /// Last event this card has seen; events after it are new. Seeded on appear so old ones do not replay.
    @State private var seenEventID: String?

    private var working: Bool { session.isWorking }

    var body: some View {
        Button { selected = session.id } label: {
            Group {
                switch style {
                case .detailed: detailed
                case .compact: compact
                case .tiles: tile
                }
            }
            .scaleEffect(1 + 0.04 * pulse)
            .saturation(working ? 1 : 0)
            .opacity(working ? 1 : 0.5)
            .animation(reduceMotion ? SidebarMotion.fade : .easeInOut(duration: 0.6), value: working)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .popover(isPresented: Binding(
            get: { selected == session.id },
            set: { open in if !open && selected == session.id { selected = nil } }
        ), arrowEdge: .trailing) { AgentDetailView(session: session) }
        .onAppear { seenEventID = session.events.last?.id }
        .onChange(of: session.events) { events in react(events) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
    }

    private var indent: CGFloat { subagent && style != .tiles ? 14 : 0 }

    private var detailed: some View {
        HStack(alignment: .top, spacing: 8) {
            icon(22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(session.title).font(.caption.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    AgentTimer(session: session)
                    if working { BreathingDot() }
                }
                if let folder { Text(folder).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                ForEach(session.events.suffix(fills ? 12 : 4)) { event in
                    Text(event.text).font(.caption2).foregroundStyle(.secondary).lineLimit(fills ? 2 : 1)
                }
            }
        }
        .padding(8)
        .frame(maxHeight: fills ? .infinity : nil, alignment: .topLeading)
        .clipped()
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        .padding(.leading, indent)
    }

    private var compact: some View {
        HStack(alignment: .top, spacing: 6) {
            icon(20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(session.title).font(.caption.weight(.semibold)).lineLimit(1)
                    if linked { linkGlyph }
                    Spacer(minLength: 0)
                    if working { BreathingDot() }
                }
                HStack(spacing: 4) {
                    AgentTimer(session: session)
                    Text(session.events.last?.text ?? "").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        .padding(.leading, indent)
    }

    private var tile: some View {
        VStack(spacing: 2) {
            icon(side * 0.42)
            AgentTimer(session: session).font(.system(size: 9).monospacedDigit()).minimumScaleFactor(0.6).lineLimit(1)
        }
        .frame(width: side, height: side)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        .overlay(alignment: .topTrailing) { if working { BreathingDot().padding(3) } }
        .overlay(alignment: .topLeading) { if linked { linkGlyph.padding(3) } }
    }

    private var linkGlyph: some View {
        Image(systemName: "link")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(linkOn ? Color.accentColor : Color.secondary)
    }

    /// The tool icon with the one-shot commit ring, check glyph and message bubble over it.
    private func icon(_ size: CGFloat) -> some View {
        AgentIcon(tool: session.tool)
            .frame(width: size, height: size)
            .overlay {
                Circle()
                    .stroke(Color.green, lineWidth: 1.5)
                    .scaleEffect(1 + 0.6 * ring)
                    .opacity(ringOn ? Double(1 - ring) : 0)
            }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: size * 0.55))
                    .foregroundStyle(.green)
                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                    .scaleEffect(glyphOn && !reduceMotion ? 1 : 0.4)
                    .opacity(glyphOn ? 1 : 0)
            }
            .overlay {
                Image(systemName: "bubble.left.fill")
                    .font(.system(size: size * 0.4))
                    .foregroundStyle(.secondary)
                    .offset(x: bubble * size * (reduceMotion ? 0 : 0.9))
                    .opacity(bubbleOn ? Double(1 - bubble) : 0)
            }
    }

    private var folder: String? {
        session.cwd.map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    private var label: String {
        let state = working ? "working" : "stopped"
        return "\(session.tool.displayName), \(session.title), \(state), elapsed \(AgentLayout.elapsedText(elapsed))"
    }

    private var elapsed: TimeInterval {
        (session.finishedAt ?? Date()).timeIntervalSince(session.startedAt)
    }

    // MARK: - One-shot reactions to new events

    /// Reacts once per kind to every event that arrived since the last one seen.
    /// If the seen event was trimmed from the list, only the newest event counts as new.
    private func react(_ events: [AgentEvent]) {
        let fresh: ArraySlice<AgentEvent>
        if let seen = seenEventID, let index = events.lastIndex(where: { $0.id == seen }) {
            fresh = events[(index + 1)...]
        } else {
            fresh = events.suffix(1)
        }
        seenEventID = events.last?.id
        let kinds = Set(fresh.map(\.kind))
        if kinds.contains(.commit) { commitFlash() }
        if kinds.contains(.message) {
            messageFlash()
            if linked { linkFlash() }
        }
    }

    private func commitFlash() {
        withAnimation(reduceMotion ? SidebarMotion.fade : .spring(response: 0.3, dampingFraction: 1)) { glyphOn = true }
        if !reduceMotion {
            ringOn = true
            ring = 0
            DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.7)) { ring = 1 } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { ringOn = false }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            withAnimation(SidebarMotion.fade) { glyphOn = false }
        }
    }

    private func messageFlash() {
        bubbleOn = true
        bubble = 0
        DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.9)) { bubble = 1 } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.95) { bubbleOn = false }
        guard !reduceMotion else { return }
        withAnimation(.easeOut(duration: 0.15)) { pulse = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            withAnimation(.easeIn(duration: 0.25)) { pulse = 0 }
        }
    }

    private func linkFlash() {
        withAnimation(SidebarMotion.hover) { linkOn = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            withAnimation(SidebarMotion.hover) { linkOn = false }
        }
    }
}

/// Elapsed time since start. Ticks once a second only while working, and freezes at finishedAt.
struct AgentTimer: View {
    let session: AgentSession

    var body: some View {
        Group {
            if let end = session.finishedAt {
                Text(AgentLayout.elapsedText(end.timeIntervalSince(session.startedAt)))
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(AgentLayout.elapsedText(context.date.timeIntervalSince(session.startedAt)))
                }
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
    }
}

/// Status dot that breathes while an agent works. Its own animation stops when the view is removed.
private struct BreathingDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var up = false

    var body: some View {
        Circle()
            .fill(Color.accentColor)
            .frame(width: 5, height: 5)
            .opacity(up || reduceMotion ? 1 : 0.35)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { up = true }
            }
    }
}

/// The app icon of the tool, or an SF Symbol in the tool's colour when the app is not installed.
struct AgentIcon: View {
    let tool: AgentTool

    var body: some View {
        if let image = AgentIcons.image(for: tool) {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: tool.symbol)
                .resizable()
                .scaledToFit()
                .foregroundStyle(tool.tint)
        }
    }
}

/// Installed app icons, looked up once per tool.
@MainActor
enum AgentIcons {
    private static var images: [AgentTool: NSImage] = [:]
    private static var missing: Set<AgentTool> = []

    static func image(for tool: AgentTool) -> NSImage? {
        if let hit = images[tool] { return hit }
        if missing.contains(tool) { return nil }
        guard let path = tool.appPaths.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            missing.insert(tool)
            return nil
        }
        let image = NSWorkspace.shared.icon(forFile: path)
        images[tool] = image
        return image
    }
}

extension AgentTool {
    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    var appPaths: [String] {
        switch self {
        case .claude: return ["/Applications/Claude.app"]
        case .codex: return ["/Applications/Codex.app", "/Applications/ChatGPT.app"]
        case .antigravity: return ["/Applications/Antigravity.app"]
        }
    }

    var symbol: String {
        switch self {
        case .claude: return "sparkle"
        case .codex: return "terminal"
        case .antigravity: return "atom"
        }
    }

    var tint: Color {
        switch self {
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: return Color(red: 0.13, green: 0.6, blue: 0.6)
        case .antigravity: return Color(red: 0.25, green: 0.52, blue: 0.96)
        }
    }
}

extension AgentEvent.Kind {
    var symbol: String {
        switch self {
        case .text: return "text.bubble"
        case .tool: return "hammer"
        case .commit: return "checkmark.circle"
        case .message: return "bubble.left.and.bubble.right"
        }
    }
}

/// Title, folder, timer and every transcript event for one agent.
struct AgentDetailView: View {
    let session: AgentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AgentIcon(tool: session.tool).frame(width: 18, height: 18)
                Text(session.title).font(.headline).lineLimit(2)
                Spacer(minLength: 4)
                AgentTimer(session: session)
            }
            if let cwd = session.cwd {
                Text(cwd).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(session.events) { event in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: event.kind.symbol)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 14)
                            Text(event.text).font(.caption).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 320, height: 360)
    }
}
