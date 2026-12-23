import Foundation

/// Claude Code. Each running session writes ~/.claude/sessions/<pid>.json; its transcript is
/// ~/.claude/projects/<dir>/<sessionId>.jsonl and its subagents are in <sessionId>/subagents/.
final class ClaudeProvider: AgentProvider {
    /// A subagent whose file has been quiet this long counts as stopped once its parent is idle.
    static let quietAfter: TimeInterval = 120
    static let eventLimit = 12

    private let home: URL
    private let transcripts = AgentFileCache<[AgentEvent]>()

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    func sessions(now: Date) -> [AgentSession] {
        defer { transcripts.endPoll() }
        var result: [AgentSession] = []
        for file in AgentFiles.children(of: home.appendingPathComponent(".claude/sessions"))
        where file.pathExtension == "json" {
            guard let info = AgentFiles.readObject(file),
                  let pid = info["pid"] as? Int, AgentFiles.isAlive(pid),
                  let sid = info["sessionId"] as? String, !sid.isEmpty, !sid.contains("/") else { continue }

            let cwd = info["cwd"] as? String
            let busy = info["status"] as? String == "busy"
            let statusAt = AgentFiles.date(info["statusUpdatedAt"]) ?? now
            let groupID = "claude:\(sid)"

            let projectDir = projectDirectory(sessionID: sid)
            let main = projectDir.flatMap { parsed($0.appendingPathComponent(sid + ".jsonl")) }
            let subagents = subagentSessions(sid: sid, parentID: groupID, cwd: cwd, parentBusy: busy,
                                             now: now, projectDir: projectDir)
            let groupWorking = busy || subagents.contains { $0.isWorking }
            let lastActivity = max(statusAt, main?.stat.modified ?? .distantPast,
                                   subagents.map(\.lastActivity).max() ?? .distantPast)
            // Only agentic groups show; a stopped one lingers for `lingerAfterStop` after its last activity.
            guard groupWorking || now.timeIntervalSince(lastActivity) < AgentMonitor.lingerAfterStop else { continue }

            result.append(AgentSession(
                id: groupID,
                tool: .claude,
                title: AgentFiles.oneLine(info["name"] as? String) ?? AgentFiles.folderName(cwd) ?? "Claude Code",
                cwd: cwd,
                parentID: nil,
                startedAt: AgentFiles.date(info["startedAt"]) ?? statusAt,
                finishedAt: busy ? nil : statusAt,
                lastActivity: lastActivity,
                events: Array((main?.events ?? []).suffix(Self.eventLimit))
            ))
            result += subagents
        }
        return result
    }

    private func subagentSessions(sid: String, parentID: String, cwd: String?, parentBusy: Bool,
                                  now: Date, projectDir: URL?) -> [AgentSession] {
        guard let projectDir else { return [] }
        let folder = projectDir.appendingPathComponent(sid).appendingPathComponent("subagents")
        let files = AgentFiles.children(of: folder)
            .filter { $0.lastPathComponent.hasPrefix("agent-") && $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        return files.compactMap { file in
            guard let run = parsed(file) else { return nil }
            let name = file.deletingPathExtension().lastPathComponent
            let meta = AgentFiles.readObject(folder.appendingPathComponent(name + ".meta.json"))
            let finished = (meta?["finished"] as? Bool) ?? false
            let quiet = now.timeIntervalSince(run.stat.modified) > Self.quietAfter
            let stopped = finished || (quiet && !parentBusy)
            return AgentSession(
                id: "\(parentID):\(name)",
                tool: .claude,
                title: AgentFiles.oneLine(meta?["description"] as? String) ?? "Subagent",
                cwd: cwd,
                parentID: parentID,
                startedAt: run.stat.created,
                finishedAt: stopped ? run.stat.modified : nil,
                lastActivity: run.stat.modified,
                events: Array(run.events.suffix(Self.eventLimit))
            )
        }
    }

    private func parsed(_ url: URL) -> (stat: AgentFiles.Stat, events: [AgentEvent])? {
        guard let stat = AgentFiles.stat(url) else { return nil }
        let events = transcripts.value(key: url.path, stamp: stat) { Self.events(in: AgentFiles.tailLines(url)) }
        return (stat, events ?? [])
    }

    /// The project folder holding the session's transcript or its subagent folder.
    private func projectDirectory(sessionID: String) -> URL? {
        let projects = home.appendingPathComponent(".claude/projects")
        let fm = FileManager.default
        return AgentFiles.children(of: projects).first { dir in
            fm.fileExists(atPath: dir.appendingPathComponent(sessionID + ".jsonl").path)
                || fm.fileExists(atPath: dir.appendingPathComponent(sessionID).path)
        }
    }

    static func events(in lines: [AgentFiles.Line]) -> [AgentEvent] {
        var events: [AgentEvent] = []
        for line in lines {
            guard let row = AgentFiles.object(line.text), row["type"] as? String == "assistant",
                  let message = row["message"] as? [String: Any],
                  let blocks = message["content"] as? [[String: Any]] else { continue }
            let uuid = row["uuid"] as? String ?? String(line.offset)
            let date = AgentFiles.date(row["timestamp"]) ?? Date()
            for (index, block) in blocks.enumerated() {
                let id = "\(uuid)#\(index)"
                switch block["type"] as? String ?? "" {
                case "text":
                    if let event = AgentFiles.event(id: id, kind: .text, label: "",
                                                    detail: block["text"] as? String ?? "", date: date) {
                        events.append(event)
                    }
                case "tool_use":
                    let name = block["name"] as? String ?? "Tool"
                    let input = block["input"] as? [String: Any] ?? [:]
                    if let event = classify(name: name, input: input, id: id, date: date) {
                        events.append(event)
                    }
                default:
                    break
                }
            }
        }
        return events
    }

    private static func classify(name: String, input: [String: Any], id: String, date: Date) -> AgentEvent? {
        let detail = AgentFiles.firstString(input, ["description", "command", "file_path", "pattern",
                                                    "query", "skill", "to", "subagent_type"]) ?? ""
        switch name {
        case "Bash":
            let commit = AgentFiles.isCommit(input["command"] as? String ?? "")
            return AgentFiles.event(id: id, kind: commit ? .commit : .tool,
                                    label: commit ? "Commit" : "Bash", detail: detail, date: date)
        case "Agent", "SendMessage", "SubagentHandback":
            return AgentFiles.event(id: id, kind: .message, label: name, detail: detail, date: date)
        default:
            return AgentFiles.event(id: id, kind: .tool, label: name, detail: detail, date: date)
        }
    }
}
