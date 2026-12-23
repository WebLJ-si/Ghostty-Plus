import Foundation

/// Codex CLI. Rollouts live in ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl; only today's and
/// yesterday's folders are read.
final class CodexProvider: AgentProvider {
    /// A turn is only working while its rollout was written within this window.
    static let activeWindow: TimeInterval = 5 * 60
    static let eventLimit = 12
    private static let shellTools: Set<String> = ["shell", "exec_command", "local_shell", "shell_command", "bash"]

    struct Rollout {
        let events: [AgentEvent]
        /// Start of the open turn (a task_started with no later task_complete), if any.
        let openSince: Date?
        /// A task_complete was read in the tail, so the last turn is known to be closed.
        let sawComplete: Bool
        /// Time of the first row in the tail; a fallback start for a turn that began before the tail.
        let firstDate: Date?
    }

    struct Meta {
        let id: String?
        let cwd: String?
    }

    private let home: URL
    private let rollouts = AgentFileCache<Rollout>()
    private let metas = AgentFileCache<Meta>()
    /// Turn start seen for each open rollout, so a long turn keeps its start after task_started leaves the tail.
    private var turnStarts: [String: Date] = [:]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    func sessions(now: Date) -> [AgentSession] {
        defer {
            rollouts.endPoll()
            metas.endPoll()
        }
        var result: [AgentSession] = []
        var open = Set<String>()
        let calendar = Calendar.current
        for dayOffset in [0, -1] {
            guard let day = calendar.date(byAdding: .day, value: dayOffset, to: now) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            guard let year = parts.year, let month = parts.month, let dayOfMonth = parts.day else { continue }
            let dir = home.appendingPathComponent(
                String(format: ".codex/sessions/%04ld/%02ld/%02ld", year, month, dayOfMonth))

            for file in AgentFiles.children(of: dir)
            where file.lastPathComponent.hasPrefix("rollout-") && file.pathExtension == "jsonl" {
                guard let stat = AgentFiles.stat(file) else { continue }
                let age = now.timeIntervalSince(stat.modified)
                guard age < Self.activeWindow else { continue }
                guard let rollout = rollouts.value(key: file.path, stamp: stat, parse: {
                    Self.parse(AgentFiles.tailLines(file))
                }) else { continue }

                // No task_complete and a fresh write: the turn is open, even if its task_started is outside the tail.
                var start = rollout.openSince
                if start == nil, !rollout.sawComplete {
                    start = turnStarts[file.path] ?? rollout.firstDate ?? stat.created
                }
                if let start { turnStarts[file.path] = start; open.insert(file.path) }
                let working = start != nil
                guard working || age < AgentMonitor.lingerAfterStop else { continue }
                let meta = metas.value(key: file.path, stamp: nil) { Self.readMeta(file) }
                let cwd = meta?.cwd
                result.append(AgentSession(
                    id: "codex:" + (meta?.id ?? file.deletingPathExtension().lastPathComponent),
                    tool: .codex,
                    title: AgentFiles.folderName(cwd) ?? "Codex",
                    cwd: cwd,
                    parentID: nil,
                    startedAt: start ?? stat.created,
                    finishedAt: working ? nil : stat.modified,
                    lastActivity: stat.modified,
                    events: Array(rollout.events.suffix(Self.eventLimit))
                ))
            }
        }
        turnStarts = turnStarts.filter { open.contains($0.key) }
        return result
    }

    static func readMeta(_ url: URL) -> Meta? {
        guard let first = AgentFiles.firstLine(url), let row = AgentFiles.object(first),
              row["type"] as? String == "session_meta",
              let payload = row["payload"] as? [String: Any] else { return nil }
        return Meta(id: payload["id"] as? String ?? payload["session_id"] as? String,
                    cwd: payload["cwd"] as? String)
    }

    static func parse(_ lines: [AgentFiles.Line]) -> Rollout {
        var events: [AgentEvent] = []
        var openSince: Date?
        var sawComplete = false
        var firstDate: Date?
        for line in lines {
            guard let row = AgentFiles.object(line.text),
                  let payload = row["payload"] as? [String: Any] else { continue }
            let id = row["ordinal"].map { "\($0)" } ?? String(line.offset)
            let date = AgentFiles.date(row["timestamp"]) ?? Date()
            firstDate = firstDate ?? date
            switch row["type"] as? String ?? "" {
            case "event_msg":
                switch payload["type"] as? String ?? "" {
                case "task_started": openSince = AgentFiles.date(payload["started_at"]) ?? date
                case "task_complete": openSince = nil; sawComplete = true
                default: break
                }
            case "response_item":
                if let event = event(payload, id: id, date: date) { events.append(event) }
            default:
                break
            }
        }
        return Rollout(events: events, openSince: openSince, sawComplete: sawComplete, firstDate: firstDate)
    }

    private static func event(_ payload: [String: Any], id: String, date: Date) -> AgentEvent? {
        switch payload["type"] as? String ?? "" {
        case "message":
            guard payload["role"] as? String == "assistant",
                  let blocks = payload["content"] as? [[String: Any]] else { return nil }
            let text = blocks.compactMap { $0["text"] as? String }.joined(separator: " ")
            return AgentFiles.event(id: id, kind: .text, label: "", detail: text, date: date)
        case "function_call", "custom_tool_call":
            let name = payload["name"] as? String ?? "tool"
            let args = arguments(payload)
            if shellTools.contains(name) || name.lowercased().contains("shell") {
                let command = shellCommand(args)
                let commit = AgentFiles.isCommit(command)
                return AgentFiles.event(id: id, kind: commit ? .commit : .tool,
                                        label: commit ? "Commit" : "Shell", detail: command, date: date)
            }
            if name.contains("agent") || name == "send_input" {
                return AgentFiles.event(id: id, kind: .message, label: name,
                                        detail: AgentFiles.firstString(args, ["message", "prompt", "target"]) ?? "",
                                        date: date)
            }
            return AgentFiles.event(id: id, kind: .tool, label: name, detail: "", date: date)
        default:
            return nil
        }
    }

    private static func arguments(_ payload: [String: Any]) -> [String: Any] {
        if let dict = payload["arguments"] as? [String: Any] { return dict }
        let text = (payload["arguments"] as? String) ?? (payload["input"] as? String) ?? ""
        return AgentFiles.object(text) ?? [:]
    }

    private static func shellCommand(_ args: [String: Any]) -> String {
        if let text = args["cmd"] as? String ?? args["command"] as? String { return text }
        return (args["command"] as? [String])?.joined(separator: " ") ?? ""
    }
}
