import Foundation

/// Claude Code. Each running session writes ~/.claude/sessions/<pid>.json; its transcript is
/// ~/.claude/projects/<dir>/<sessionId>.jsonl and its subagents are in <sessionId>/subagents/.
final class ClaudeProvider: AgentProvider {
    /// A subagent whose file has been quiet this long counts as stopped once its parent is idle.
    static let quietAfter: TimeInterval = 120
    /// A stopped subagent older than this is not shown, whatever the parent's turn says.
    static let staleAfter: TimeInterval = 10 * 60
    static let eventLimit = 12

    struct Transcript {
        let events: [AgentEvent]
        /// When the parent's current prompt was sent, if it is inside the tail that was read.
        let turnStart: Date?
        /// tool_use ids that already have a tool_result in the tail: those subagents have returned.
        let resultIDs: Set<String>
    }

    struct SubagentMeta {
        let finished: Bool
        let description: String?
        let toolUseId: String?
    }

    private let home: URL
    private let transcripts = AgentFileCache<Transcript>()
    private let metas = AgentFileCache<SubagentMeta>()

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
                  Self.isSameProcess(pid: pid, procStart: info["procStart"] as? String),
                  let sid = info["sessionId"] as? String, !sid.isEmpty, !sid.contains("/") else { continue }

            let cwd = info["cwd"] as? String
            // claude-mem's background observer is plugin housekeeping, not the user's agent work.
            if cwd?.contains("/.claude-mem/") == true { continue }
            let busy = info["status"] as? String == "busy"
            let statusAt = AgentFiles.date(info["statusUpdatedAt"]) ?? now
            let groupID = "claude:\(sid)"

            let projectDir = projectDirectory(sessionID: sid)
            let main = projectDir.flatMap { dir -> (stat: AgentFiles.Stat, value: Transcript)? in
                let file = dir.appendingPathComponent(sid + ".jsonl")
                guard let stat = AgentFiles.stat(file) else { return nil }
                return (stat, transcript(file, stat: stat))
            }
            let subagents = subagentSessions(sid: sid, parentID: groupID, cwd: cwd, parentBusy: busy,
                                             turnStart: main?.value.turnStart, returnedIDs: main?.value.resultIDs ?? [],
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
                events: Array((main?.value.events ?? []).suffix(Self.eventLimit)),
                pid: pid,
                tmuxPane: (info["tmux"] as? String)?.split(separator: ".").last.map(String.init)
            ))
            result += subagents
        }
        return result
    }

    /// False when the pid now belongs to another process, i.e. it was reused after this session ended.
    /// Keeps the session when procStart or the process start cannot be read.
    static func isSameProcess(pid: Int, procStart: String?) -> Bool {
        guard let procStart, let recorded = AgentFiles.procStart(procStart),
              let actual = AgentFiles.processStart(pid) else { return true }
        // procStart has whole seconds, so it can be up to a second below the kernel's time.
        return abs(recorded.timeIntervalSince(actual)) < 2
    }

    private func subagentSessions(sid: String, parentID: String, cwd: String?, parentBusy: Bool,
                                  turnStart: Date?, returnedIDs: Set<String>, now: Date, projectDir: URL?) -> [AgentSession] {
        guard let projectDir else { return [] }
        let folder = projectDir.appendingPathComponent(sid).appendingPathComponent("subagents")
        let files = AgentFiles.children(of: folder)
            .filter { $0.lastPathComponent.hasPrefix("agent-") && $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        return files.compactMap { file in
            // Stat and meta come first: a stopped subagent from an earlier run is dropped without being parsed.
            guard let stat = AgentFiles.stat(file) else { return nil }
            let name = file.deletingPathExtension().lastPathComponent
            let metaFile = folder.appendingPathComponent(name + ".meta.json")
            let meta = metas.value(key: metaFile.path, stamp: AgentFiles.stat(metaFile)) {
                let object = AgentFiles.readObject(metaFile)
                return SubagentMeta(finished: object?["finished"] as? Bool ?? false,
                                    description: object?["description"] as? String,
                                    toolUseId: object?["toolUseId"] as? String)
            } ?? SubagentMeta(finished: false, description: nil, toolUseId: nil)
            let quiet = now.timeIntervalSince(stat.modified) > Self.quietAfter
            // A killed subagent writes nothing more: it stops after staleAfter, or once its parent has its result.
            let returned = meta.toolUseId.map { returnedIDs.contains($0) } ?? false
            let stopped = meta.finished || (quiet && !parentBusy) || returned
                || now.timeIntervalSince(stat.modified) > Self.staleAfter
            if stopped, !Self.isCurrentRun(modified: stat.modified, turnStart: turnStart, now: now) { return nil }

            return AgentSession(
                id: "\(parentID):\(name)",
                tool: .claude,
                title: AgentFiles.oneLine(meta.description) ?? "Subagent",
                cwd: cwd,
                parentID: parentID,
                startedAt: stat.created,
                finishedAt: stopped ? stat.modified : nil,
                lastActivity: stat.modified,
                events: Array(transcript(file, stat: stat).events.suffix(Self.eventLimit))
            )
        }
    }

    /// A stopped subagent belongs to the current run when it stopped after the parent's current prompt
    /// and within `staleAfter`. An unknown prompt start (not in the tail read) leaves only the age limit.
    static func isCurrentRun(modified: Date, turnStart: Date?, now: Date) -> Bool {
        now.timeIntervalSince(modified) <= staleAfter && modified > (turnStart ?? .distantPast)
    }

    private func transcript(_ url: URL, stat: AgentFiles.Stat) -> Transcript {
        transcripts.value(key: url.path, stamp: stat) {
            let lines = AgentFiles.tailLines(url)
            return Transcript(events: Self.events(in: lines), turnStart: Self.turnStart(in: lines),
                              resultIDs: Self.resultIDs(in: lines))
        } ?? Transcript(events: [], turnStart: nil, resultIDs: [])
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

    static func resultIDs(in lines: [AgentFiles.Line]) -> Set<String> {
        var ids = Set<String>()
        for line in lines {
            guard let row = AgentFiles.object(line.text), row["type"] as? String == "user",
                  let blocks = (row["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for block in blocks where block["type"] as? String == "tool_result" {
                if let id = block["tool_use_id"] as? String { ids.insert(id) }
            }
        }
        return ids
    }

    /// Timestamp of the last user row that carries text (a prompt, not a tool result).
    static func turnStart(in lines: [AgentFiles.Line]) -> Date? {
        var start: Date?
        for line in lines {
            guard let row = AgentFiles.object(line.text), row["type"] as? String == "user",
                  let message = row["message"] as? [String: Any] else { continue }
            let isPrompt: Bool
            if message["content"] is String {
                isPrompt = true
            } else {
                isPrompt = (message["content"] as? [[String: Any]])?.contains { $0["type"] as? String == "text" } ?? false
            }
            if isPrompt, let date = AgentFiles.date(row["timestamp"]) { start = date }
        }
        return start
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
