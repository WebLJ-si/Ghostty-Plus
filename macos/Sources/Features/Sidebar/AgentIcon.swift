import AppKit
import SwiftUI
import GhosttyKit

/// An AI coding CLI running in a tab, shown as the tab row's icon.
enum AgentTool: String, CaseIterable {
    case claude, codex, antigravity

    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        }
    }

    /// The command that starts the CLI.
    var command: String { self == .antigravity ? "agy" : rawValue }

    /// True when the CLI is in one of the usual install folders.
    var isInstalled: Bool {
        ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin"]
            .contains { FileManager.default.isExecutableFile(atPath: "\($0)/\(command)") }
    }

    /// The agent CLI in front of this terminal.
    @MainActor
    static func running(in view: Ghostty.SurfaceView) -> AgentTool? {
        if let pid = view.surfaceModel?.foregroundPID {
            var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            if proc_pidpath(Int32(truncatingIfNeeded: pid), &buffer, UInt32(buffer.count)) > 0 {
                let path = String(cString: buffer)
                let name = (path as NSString).lastPathComponent
                // Claude Code's binary is named after its version, so look at the whole path.
                if path.contains("/claude") { return .claude }
                if name.hasPrefix("codex") { return .codex }
                if name == "agy" { return .antigravity }
            }
        }
        // Behind tmux only the title tells: Claude Code puts a star or a spinner in front.
        if ["✳", "⠂", "⠐"].contains(where: view.title.hasPrefix) { return .claude }
        return nil
    }

    private var appPaths: [String] {
        switch self {
        case .claude: ["/Applications/Claude.app"]
        case .codex: ["/Applications/Codex.app", "/Applications/ChatGPT.app"]
        case .antigravity: ["/Applications/Antigravity.app"]
        }
    }

    var appIcon: NSImage? {
        appPaths.first { FileManager.default.fileExists(atPath: $0) }
            .map { NSWorkspace.shared.icon(forFile: $0) }
    }
}

/// The tool's installed app icon, or a plain symbol when the app is not there.
struct AgentIcon: View {
    let tool: AgentTool

    var body: some View {
        if let image = tool.appIcon {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: "sparkle").resizable().scaledToFit()
        }
    }
}
