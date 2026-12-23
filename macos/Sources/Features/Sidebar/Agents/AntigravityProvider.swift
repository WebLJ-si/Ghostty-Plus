import Foundation
import SQLite3

/// Antigravity. Each conversation writes <brain>/<conversationId>/.system_generated/logs/transcript.jsonl.
/// Titles, folders and parent links come from conversation_summaries.db, opened read-only.
final class AntigravityProvider: AgentProvider {
    /// A conversation written within this window is working, whatever its last step says.
    static let activeWindow: TimeInterval = 60
    /// Older than this, a conversation whose last step is not DONE is no longer looked at.
    static let staleWindow: TimeInterval = 5 * 60
    static let eventLimit = 12
    /// Statuses that end a conversation; they show grey instead of working.
    static let terminalStatuses: Set<String> = ["DONE", "ERROR", "CANCELED"]

    struct Run {
        let events: [AgentEvent]
        let lastStatus: String?
    }

    struct Row {
        let title: String?
        let workspace: String?
        let parentID: String?
    }

    private let home: URL
    private let runs = AgentFileCache<Run>()

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    func sessions(now: Date) -> [AgentSession] {
        defer { runs.endPoll() }
        let brains = [".gemini/antigravity/brain", ".gemini/antigravity-cli/brain"]

        var found: [(id: String, stat: AgentFiles.Stat, run: Run)] = []
        var seen = Set<String>()
        for brain in brains {
            for dir in AgentFiles.children(of: home.appendingPathComponent(brain)) {
                let id = dir.lastPathComponent
                let file = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                guard seen.insert(id).inserted, let stat = AgentFiles.stat(file),
                      now.timeIntervalSince(stat.modified) < Self.staleWindow,
                      let run = runs.value(key: file.path, stamp: stat, parse: { Self.parse(AgentFiles.tailLines(file)) })
                else { continue }
                found.append((id, stat, run))
            }
        }
        guard !found.isEmpty else { return [] }

        let rows = summaryRows()
        let included = Set(found.map(\.id))
        // Written within activeWindow: working, whatever the status (DONE is written after every step).
        // After that, working only while the last status is not terminal. The stop time is activeWindow after the last write.
        let states = found.map { item -> Date? in
            if now.timeIntervalSince(item.stat.modified) < Self.activeWindow { return nil }
            if let status = item.run.lastStatus, !Self.terminalStatuses.contains(status) { return nil }
            return item.stat.modified.addingTimeInterval(Self.activeWindow)
        }
        let workingIDs = Set(zip(found, states).filter { $0.1 == nil }.map { $0.0.id })
        var result: [AgentSession] = []
        for ((id, stat, run), stopped) in zip(found, states) {
            let row = rows[id]
            let parent = row?.parentID.flatMap { included.contains($0) ? "antigravity:\($0)" : nil }
            // A stopped conversation lingers, and a stopped child stays while its parent is still working.
            let lingering = stopped.map { now.timeIntervalSince($0) < AgentMonitor.lingerAfterStop } ?? true
            let parentWorking = row?.parentID.map { workingIDs.contains($0) } ?? false
            guard workingIDs.contains(id) || lingering || parentWorking else { continue }
            let cwd = row?.workspace
            result.append(AgentSession(
                id: "antigravity:\(id)",
                tool: .antigravity,
                title: AgentFiles.oneLine(row?.title) ?? AgentFiles.folderName(cwd) ?? "Antigravity",
                cwd: cwd,
                parentID: parent,
                startedAt: stat.created,
                finishedAt: stopped,
                lastActivity: stat.modified,
                events: Array(run.events.suffix(Self.eventLimit))
            ))
        }
        return result
    }

    static func parse(_ lines: [AgentFiles.Line]) -> Run {
        var events: [AgentEvent] = []
        var lastStatus: String?
        for line in lines {
            guard let row = AgentFiles.object(line.text) else { continue }
            lastStatus = row["status"] as? String ?? lastStatus
            guard row["type"] as? String == "PLANNER_RESPONSE" else { continue }
            let step = (row["step_index"] as? Int).map(String.init) ?? String(line.offset)
            let date = AgentFiles.date(row["created_at"]) ?? Date()
            if let text = row["content"] as? String,
               let event = AgentFiles.event(id: "\(step)#text", kind: .text, label: "", detail: text, date: date) {
                events.append(event)
            }
            for (index, call) in ((row["tool_calls"] as? [[String: Any]]) ?? []).enumerated() {
                if let event = event(call, id: "\(step)#\(index)", date: date) { events.append(event) }
            }
        }
        return Run(events: events, lastStatus: lastStatus)
    }

    private static func event(_ call: [String: Any], id: String, date: Date) -> AgentEvent? {
        let name = call["name"] as? String ?? "tool"
        let args = call["args"] as? [String: Any] ?? [:]
        switch name {
        case "run_command":
            let command = args["CommandLine"] as? String ?? ""
            let commit = AgentFiles.isCommit(command)
            return AgentFiles.event(id: id, kind: commit ? .commit : .tool, label: commit ? "Commit" : "Shell",
                                    detail: AgentFiles.firstString(args, ["toolSummary"]) ?? command, date: date)
        case "send_message":
            return AgentFiles.event(id: id, kind: .message, label: "Message",
                                    detail: AgentFiles.firstString(args, ["Recipient"]) ?? "", date: date)
        case "invoke_subagent":
            return AgentFiles.event(id: id, kind: .message, label: "Subagent",
                                    detail: AgentFiles.firstString(args, ["Role", "TypeName"]) ?? "", date: date)
        default:
            let file = AgentFiles.firstString(args, ["Path"]).map { URL(fileURLWithPath: $0).lastPathComponent }
            return AgentFiles.event(id: id, kind: .tool, label: name,
                                    detail: file ?? AgentFiles.firstString(args, ["toolSummary"]) ?? "", date: date)
        }
    }

    /// Summary rows by conversation id. Missing or unreadable database means no rows, never an error.
    private func summaryRows() -> [String: Row] {
        let path = home.appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db").path
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            return [:]
        }
        defer { sqlite3_close(db) }

        var statement: OpaquePointer?
        let sql = "SELECT conversation_id, title, workspace_uris, parent_conversation_id FROM conversation_summaries"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }

        var rows: [String: Row] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = Self.column(statement, 0) else { continue }
            rows[id] = Row(title: Self.column(statement, 1),
                           workspace: Self.workspacePath(Self.column(statement, 2)),
                           parentID: Self.column(statement, 3))
        }
        return rows
    }

    private static func column(_ statement: OpaquePointer?, _ index: Int32) -> String? {
        guard let text = sqlite3_column_text(statement, index) else { return nil }
        let value = String(cString: text)
        return value.isEmpty ? nil : value
    }

    /// workspace_uris holds a JSON list or one file:// URI; the first folder is the session's cwd.
    private static func workspacePath(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var value = raw
        if raw.hasPrefix("["), let data = raw.data(using: .utf8),
           let list = try? JSONSerialization.jsonObject(with: data) as? [String], let first = list.first {
            value = first
        }
        if value.hasPrefix("file://"), let url = URL(string: value) { return url.path }
        return value
    }
}
