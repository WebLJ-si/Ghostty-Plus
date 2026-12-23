import Foundation
import SQLite3
import Testing
@testable import Ghostty

/// Fixtures are invented and written into a temp home, one per test.
struct AgentProviderTests {
    private func makeHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("agent-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, to url: URL, modified: Date? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
    }

    private func json(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    private func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    private func ms(_ date: Date) -> Int { Int(date.timeIntervalSince1970 * 1000) }

    // MARK: Claude Code

    private func claudeSession(home: URL, pid: Int = Int(getpid()), sessionID: String = "s1",
                               status: String, statusAt: Date, now: Date, procStart: String? = nil) throws -> URL {
        let file = home.appendingPathComponent(".claude/sessions/\(pid).json")
        var info: [String: Any] = [
            "pid": pid, "sessionId": sessionID, "cwd": "/work/demo", "startedAt": ms(now - 600),
            "status": status, "statusUpdatedAt": ms(statusAt), "name": "Refactor parser",
        ]
        info["procStart"] = procStart
        try write(json(info), to: file)
        return home.appendingPathComponent(".claude/projects/-work-demo/\(sessionID).jsonl")
    }

    @Test func busyClaudeSessionReportsTextAndCommit() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let transcript = try claudeSession(home: home, status: "busy", statusAt: now - 5, now: now)
        try write("""
        {"type":"user","uuid":"u0","timestamp":"\(iso(now))","message":{"role":"user","content":"hi"}}
        not json at all
        {"type":"assistant","uuid":"a1","timestamp":"\(iso(now))","message":{"content":[{"type":"text","text":"Looking at it"},{"type":"tool_use","name":"Bash","input":{"command":"git commit -m fix","description":"Commit the parser fix"}}]}}
        """, to: transcript)

        let sessions = ClaudeProvider(home: home).sessions(now: now)
        #expect(sessions.count == 1)
        let session = try #require(sessions.first)
        #expect(session.tool == .claude)
        #expect(session.isWorking)
        #expect(session.title == "Refactor parser")
        #expect(session.cwd == "/work/demo")
        #expect(session.events.map(\.kind) == [.text, .commit])
        #expect(session.events.map(\.id) == ["a1#0", "a1#1"])
        #expect(session.events[1].text == "Commit: Commit the parser fix")
    }

    @Test func idleClaudeSessionWithoutWorkingSubagentsIsHidden() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        _ = try claudeSession(home: home, status: "idle", statusAt: now - 600, now: now)
        #expect(ClaudeProvider(home: home).sessions(now: now).isEmpty)
    }

    @Test func justStoppedClaudeSessionLingers() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        _ = try claudeSession(home: home, status: "idle", statusAt: now - 10, now: now)
        let sessions = ClaudeProvider(home: home).sessions(now: now)
        #expect(sessions.count == 1)
        #expect(sessions.first?.isWorking == false)
        #expect(abs((sessions.first?.finishedAt ?? .distantPast).timeIntervalSince(now - 10)) < 0.01)
    }

    @Test func deadProcessIsIgnored() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        _ = try claudeSession(home: home, pid: 2_147_483_646, status: "busy", statusAt: now, now: now)
        #expect(ClaudeProvider(home: home).sessions(now: now).isEmpty)
    }

    /// procStart as Claude Code writes it: UTC, whole seconds.
    private func procStartText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter.string(from: date)
    }

    @Test func sessionWhosePidWasReusedIsIgnored() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let started = try #require(AgentFiles.processStart(Int(getpid())))
        _ = try claudeSession(home: home, status: "busy", statusAt: now, now: now, procStart: procStartText(started))
        #expect(ClaudeProvider(home: home).sessions(now: now).count == 1)

        // The same pid, but the file was written by an earlier process an hour before this one started.
        _ = try claudeSession(home: home, status: "busy", statusAt: now, now: now,
                              procStart: procStartText(started - 3600))
        #expect(ClaudeProvider(home: home).sessions(now: now).isEmpty)

        // An unreadable procStart keeps today's behaviour.
        _ = try claudeSession(home: home, status: "busy", statusAt: now, now: now, procStart: "not a date")
        #expect(ClaudeProvider(home: home).sessions(now: now).count == 1)
    }

    @Test func subagentsFollowTheirParent() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let transcript = try claudeSession(home: home, status: "busy", statusAt: now, now: now)
        let subagents = transcript.deletingLastPathComponent().appendingPathComponent("s1/subagents")
        try write(json(["description": "Run the tests", "finished": false]),
                  to: subagents.appendingPathComponent("agent-a.meta.json"))
        try write("{\"type\":\"assistant\",\"uuid\":\"x\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"Running\"}]}}\n",
                  to: subagents.appendingPathComponent("agent-a.jsonl"))
        try write(json(["description": "Old review", "finished": true]),
                  to: subagents.appendingPathComponent("agent-b.meta.json"))
        try write("{\"type\":\"assistant\",\"uuid\":\"y\",\"message\":{\"content\":[]}}\n",
                  to: subagents.appendingPathComponent("agent-b.jsonl"))

        let sessions = ClaudeProvider(home: home).sessions(now: now)
        #expect(sessions.map(\.id) == ["claude:s1", "claude:s1:agent-a", "claude:s1:agent-b"])
        #expect(sessions[1].parentID == "claude:s1")
        #expect(sessions[1].title == "Run the tests")
        #expect(sessions[1].isWorking)
        #expect(sessions[2].isWorking == false)
    }

    @Test func quietSubagentUnderIdleParentIsStoppedAndGroupVanishes() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let transcript = try claudeSession(home: home, status: "idle", statusAt: now - 900, now: now)
        let old = now - 400
        let subagent = transcript.deletingLastPathComponent().appendingPathComponent("s1/subagents/agent-c.jsonl")
        try write("{\"type\":\"assistant\",\"uuid\":\"z\",\"message\":{\"content\":[]}}\n", to: subagent, modified: old)
        try write(json(["description": "Quiet"]),
                  to: subagent.deletingPathExtension().appendingPathExtension("meta.json"))
        #expect(ClaudeProvider(home: home).sessions(now: now).isEmpty)
    }

    @Test func transcriptChangesAreReadAgain() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let transcript = try claudeSession(home: home, status: "busy", statusAt: now, now: now)
        try write("{\"type\":\"assistant\",\"uuid\":\"p\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"one\"}]}}\n",
                  to: transcript)
        let provider = ClaudeProvider(home: home)
        #expect(provider.sessions(now: now).first?.events.count == 1)
        try write("{\"type\":\"assistant\",\"uuid\":\"q\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"second\"}]}}\n",
                  to: transcript)
        #expect(provider.sessions(now: now).first?.events.count == 1)
        #expect(provider.sessions(now: now).first?.events.first?.id == "q#0")
    }

    /// A parent transcript whose current prompt was sent `promptAge` seconds ago.
    private func claudePrompt(_ transcript: URL, promptAge: TimeInterval, now: Date) throws -> URL {
        try write("{\"type\":\"user\",\"uuid\":\"u1\",\"timestamp\":\"\(iso(now - promptAge))\",\"message\":{\"role\":\"user\",\"content\":\"go\"}}\n",
                  to: transcript)
        return transcript.deletingLastPathComponent().appendingPathComponent("s1/subagents")
    }

    @Test func stoppedSubagentsFromEarlierTurnsAreHidden() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let transcript = try claudeSession(home: home, status: "idle", statusAt: now - 5, now: now)
        let subagents = try claudePrompt(transcript, promptAge: 60, now: now)
        try write(json(["description": "This turn", "finished": true]),
                  to: subagents.appendingPathComponent("agent-new.meta.json"))
        try write("{\"type\":\"assistant\",\"uuid\":\"n\",\"message\":{\"content\":[]}}\n",
                  to: subagents.appendingPathComponent("agent-new.jsonl"), modified: now - 30)
        try write(json(["description": "Last turn", "finished": true]),
                  to: subagents.appendingPathComponent("agent-old.meta.json"))
        try write("{\"type\":\"assistant\",\"uuid\":\"o\",\"message\":{\"content\":[]}}\n",
                  to: subagents.appendingPathComponent("agent-old.jsonl"), modified: now - 120)

        let sessions = ClaudeProvider(home: home).sessions(now: now)
        #expect(sessions.map(\.id) == ["claude:s1", "claude:s1:agent-new"])
        #expect(sessions.last?.isWorking == false)
    }

    @Test func stoppedSubagentsOlderThanTenMinutesAreHiddenEvenInALongTurn() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let transcript = try claudeSession(home: home, status: "idle", statusAt: now - 5, now: now)
        let subagents = try claudePrompt(transcript, promptAge: 3600, now: now)
        try write(json(["description": "Ten minutes and more", "finished": true]),
                  to: subagents.appendingPathComponent("agent-a.meta.json"))
        try write("{\"type\":\"assistant\",\"uuid\":\"a\",\"message\":{\"content\":[]}}\n",
                  to: subagents.appendingPathComponent("agent-a.jsonl"), modified: now - 700)
        try write(json(["description": "Recent", "finished": true]),
                  to: subagents.appendingPathComponent("agent-b.meta.json"))
        try write("{\"type\":\"assistant\",\"uuid\":\"b\",\"message\":{\"content\":[]}}\n",
                  to: subagents.appendingPathComponent("agent-b.jsonl"), modified: now - 300)

        let sessions = ClaudeProvider(home: home).sessions(now: now)
        #expect(sessions.map(\.id) == ["claude:s1", "claude:s1:agent-b"])
    }

    @Test func killedSubagentUnderBusyParentStopsOnceItsResultArrives() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let transcript = try claudeSession(home: home, status: "busy", statusAt: now, now: now)
        try write("""
        {"type":"user","uuid":"u1","timestamp":"\(iso(now - 60))","message":{"role":"user","content":"go"}}
        {"type":"user","uuid":"r1","timestamp":"\(iso(now - 20))","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_done","content":"ok"}]}}
        """, to: transcript)
        let subagents = transcript.deletingLastPathComponent().appendingPathComponent("s1/subagents")
        try write(json(["description": "Returned", "toolUseId": "toolu_done"]),
                  to: subagents.appendingPathComponent("agent-r.meta.json"))
        try write("{\"type\":\"assistant\",\"uuid\":\"r\",\"message\":{\"content\":[]}}\n",
                  to: subagents.appendingPathComponent("agent-r.jsonl"), modified: now - 20)

        let session = try #require(ClaudeProvider(home: home).sessions(now: now).first { $0.id == "claude:s1:agent-r" })
        #expect(session.isWorking == false)
        #expect(session.finishedAt != nil)
    }

    @Test func silentSubagentUnderBusyParentStopsAfterTenMinutes() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let transcript = try claudeSession(home: home, status: "busy", statusAt: now, now: now)
        let subagents = transcript.deletingLastPathComponent().appendingPathComponent("s1/subagents")
        try write(json(["description": "Still going", "toolUseId": "toolu_live"]),
                  to: subagents.appendingPathComponent("agent-live.meta.json"))
        try write("{\"type\":\"assistant\",\"uuid\":\"l\",\"message\":{\"content\":[]}}\n",
                  to: subagents.appendingPathComponent("agent-live.jsonl"), modified: now - 300)
        try write(json(["description": "Killed", "toolUseId": "toolu_dead"]),
                  to: subagents.appendingPathComponent("agent-dead.meta.json"))
        try write("{\"type\":\"assistant\",\"uuid\":\"d\",\"message\":{\"content\":[]}}\n",
                  to: subagents.appendingPathComponent("agent-dead.jsonl"), modified: now - 700)

        let sessions = ClaudeProvider(home: home).sessions(now: now)
        #expect(sessions.map(\.id) == ["claude:s1", "claude:s1:agent-live"])
        #expect(sessions.last?.isWorking == true)
    }

    // MARK: Codex

    private func codexDay(home: URL, now: Date) -> URL {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let path = String(format: ".codex/sessions/%04ld/%02ld/%02ld", parts.year!, parts.month!, parts.day!)
        return home.appendingPathComponent(path)
    }

    private func codexRollout(home: URL, now: Date, lines: [String], modified: Date, metaAt: Date? = nil) throws {
        let meta = json(["timestamp": iso(metaAt ?? now), "type": "session_meta",
                         "payload": ["id": "c1", "cwd": "/work/app", "thread_source": "user"]])
        let file = codexDay(home: home, now: now).appendingPathComponent("rollout-2026-test-c1.jsonl")
        try write(([meta] + lines).joined(separator: "\n") + "\n", to: file, modified: modified)
    }

    @Test func openCodexTurnIsWorking() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let started = Int(now.timeIntervalSince1970) - 30
        try codexRollout(home: home, now: now, lines: [
            json(["timestamp": iso(now), "type": "event_msg",
                  "payload": ["type": "task_started", "started_at": started]]),
            json(["timestamp": iso(now), "type": "response_item",
                  "payload": ["type": "function_call", "name": "exec_command",
                              "arguments": json(["cmd": "git commit -m wip"])]]),
        ], modified: now)
        let sessions = CodexProvider(home: home).sessions(now: now)
        let session = try #require(sessions.first)
        #expect(sessions.count == 1)
        #expect(session.id == "codex:c1")
        #expect(session.isWorking)
        #expect(session.title == "app")
        #expect(session.startedAt == Date(timeIntervalSince1970: TimeInterval(started)))
        #expect(session.events.map(\.kind) == [.commit])
    }

    @Test func completedCodexTurnLingersThenVanishes() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        try codexRollout(home: home, now: now, lines: [
            json(["type": "event_msg", "payload": ["type": "task_started", "started_at": 1]]),
            json(["type": "event_msg", "payload": ["type": "task_complete", "started_at": 1]]),
        ], modified: now - 10)
        let lingering = CodexProvider(home: home).sessions(now: now)
        #expect(lingering.count == 1)
        #expect(lingering.first?.isWorking == false)

        let later = CodexProvider(home: home).sessions(now: now + 60)
        #expect(later.isEmpty)
    }

    @Test func longCodexTurnWithoutItsStartInTailIsStillWorking() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let first = Date(timeIntervalSince1970: Double(Int(now.timeIntervalSince1970) - 100))
        // Enough output after the first turn rows to push them out of the 64 KB tail.
        let filler = (0..<300).map { _ in
            json(["timestamp": iso(first), "type": "response_item",
                  "payload": ["type": "message", "role": "assistant", "content": [["text": String(repeating: "x", count: 400)]]]])
        }
        try codexRollout(home: home, now: now, lines: filler + [
            json(["timestamp": iso(now), "type": "response_item",
                  "payload": ["type": "message", "role": "assistant", "content": [["text": "Still running"]]]]),
        ], modified: now, metaAt: first - 3600)
        let session = try #require(CodexProvider(home: home).sessions(now: now).first)
        #expect(session.isWorking)
        #expect(abs(session.startedAt.timeIntervalSince(first)) < 1)
    }

    @Test func codexTurnStartIsRememberedWhenItLeavesTheTail() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let started = Int(now.timeIntervalSince1970) - 200
        let provider = CodexProvider(home: home)
        try codexRollout(home: home, now: now, lines: [
            json(["type": "event_msg", "payload": ["type": "task_started", "started_at": started]]),
        ], modified: now)
        #expect(provider.sessions(now: now).first?.startedAt == Date(timeIntervalSince1970: TimeInterval(started)))

        // The turn goes on; its task_started is no longer read.
        try codexRollout(home: home, now: now, lines: [
            json(["timestamp": iso(now), "type": "response_item",
                  "payload": ["type": "function_call", "name": "exec_command", "arguments": json(["cmd": "ls"])]]),
        ], modified: now)
        let session = try #require(provider.sessions(now: now).first)
        #expect(session.isWorking)
        #expect(session.startedAt == Date(timeIntervalSince1970: TimeInterval(started)))
    }

    // MARK: Antigravity

    private func antigravityTranscript(home: URL, id: String, lines: [String], modified: Date) throws {
        let file = home.appendingPathComponent(".gemini/antigravity/brain/\(id)/.system_generated/logs/transcript.jsonl")
        try write(lines.joined(separator: "\n") + "\n", to: file, modified: modified)
    }

    private func summaryDatabase(home: URL, rows: [(id: String, title: String, workspace: String)],
                                 parents: [String: String] = [:]) throws {
        let dir = home.appendingPathComponent(".gemini/antigravity-cli")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var db: OpaquePointer?
        #expect(sqlite3_open(dir.appendingPathComponent("conversation_summaries.db").path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        sqlite3_exec(db, "CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT, parent_conversation_id TEXT)", nil, nil, nil)
        for row in rows {
            let parent = parents[row.id].map { "'\($0)'" } ?? "NULL"
            sqlite3_exec(db, "INSERT INTO conversation_summaries VALUES ('\(row.id)', '\(row.title)', '[\"\(row.workspace)\"]', \(parent))", nil, nil, nil)
        }
    }

    @Test func runningAntigravityConversationShowsTitleFolderAndCommit() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let step = "{\"step_index\":1,\"type\":\"PLANNER_RESPONSE\",\"status\":\"DONE\",\"created_at\":\"\(iso(now))\",\"content\":\"Fixing it\",\"tool_calls\":[{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"git commit -am fix\",\"toolSummary\":\"Commit the fix\"}}]}"
        try antigravityTranscript(home: home, id: "conv-1", lines: [step], modified: now)
        try summaryDatabase(home: home, rows: [(id: "conv-1", title: "Fix build", workspace: "file:///work/site")])

        let session = try #require(AntigravityProvider(home: home).sessions(now: now).first)
        #expect(session.id == "antigravity:conv-1")
        #expect(session.isWorking)
        #expect(session.title == "Fix build")
        #expect(session.cwd == "/work/site")
        #expect(session.events.map(\.kind) == [.text, .commit])
        #expect(session.events[1].text == "Commit: Commit the fix")
    }

    @Test func finishedAntigravityConversationIsHiddenAfterLinger() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let done = "{\"step_index\":1,\"type\":\"GENERIC\",\"status\":\"DONE\",\"created_at\":\"\(iso(now))\",\"content\":\"ok\"}"
        try antigravityTranscript(home: home, id: "conv-2", lines: [done], modified: now - 200)
        #expect(AntigravityProvider(home: home).sessions(now: now).isEmpty)
    }

    @Test func stoppedAntigravityConversationsGreyOutAndLinger() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        func step(_ status: String) -> String {
            "{\"step_index\":1,\"type\":\"GENERIC\",\"status\":\"\(status)\",\"created_at\":\"\(iso(now))\",\"content\":\"end\"}"
        }
        try antigravityTranscript(home: home, id: "done", lines: [step("DONE")], modified: now - 70)
        try antigravityTranscript(home: home, id: "failed", lines: [step("ERROR")], modified: now - 70)
        try antigravityTranscript(home: home, id: "cancelled", lines: [step("CANCELED")], modified: now - 70)
        // No status: it stopped 60 s after its last write, so it lingers from then.
        try antigravityTranscript(home: home, id: "silent", lines: [
            "{\"step_index\":2,\"type\":\"GENERIC\",\"created_at\":\"\(iso(now))\",\"content\":\"...\"}",
        ], modified: now - 70)
        let sessions = AntigravityProvider(home: home).sessions(now: now)
        #expect(Set(sessions.map(\.id)) == ["antigravity:done", "antigravity:failed", "antigravity:cancelled", "antigravity:silent"])
        #expect(sessions.allSatisfy { !$0.isWorking })
        #expect(abs((sessions.first { $0.id == "antigravity:silent" }?.finishedAt ?? .distantPast).timeIntervalSince(now - 10)) < 0.01)
    }

    @Test func stoppedChildStaysWhileItsParentWorks() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let done = "{\"step_index\":1,\"type\":\"GENERIC\",\"status\":\"DONE\",\"created_at\":\"\(iso(now))\",\"content\":\"ok\"}"
        let running = "{\"step_index\":1,\"type\":\"GENERIC\",\"status\":\"RUNNING\",\"created_at\":\"\(iso(now))\",\"content\":\"...\"}"
        try antigravityTranscript(home: home, id: "boss", lines: [running], modified: now)
        try antigravityTranscript(home: home, id: "helper", lines: [done], modified: now - 120)
        try antigravityTranscript(home: home, id: "orphan", lines: [done], modified: now - 120)
        try antigravityTranscript(home: home, id: "idle-boss", lines: [done], modified: now - 120)
        try antigravityTranscript(home: home, id: "idle-child", lines: [done], modified: now - 120)
        try summaryDatabase(home: home, rows: [(id: "boss", title: "Boss", workspace: "file:///w"),
                                               (id: "helper", title: "Helper", workspace: "file:///w"),
                                               (id: "orphan", title: "Orphan", workspace: "file:///w"),
                                               (id: "idle-boss", title: "Idle", workspace: "file:///w"),
                                               (id: "idle-child", title: "Idle child", workspace: "file:///w")],
                            parents: ["helper": "boss", "idle-child": "idle-boss"])
        let ids = Set(AntigravityProvider(home: home).sessions(now: now).map(\.id))
        #expect(ids == ["antigravity:boss", "antigravity:helper"])
    }

    @Test func unfinishedStepKeepsAntigravityConversationWorkingForFiveMinutes() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        let running = "{\"step_index\":4,\"type\":\"GENERIC\",\"status\":\"RUNNING\",\"created_at\":\"\(iso(now))\",\"content\":\"...\"}"
        try antigravityTranscript(home: home, id: "conv-3", lines: [running], modified: now - 120)
        let session = try #require(AntigravityProvider(home: home).sessions(now: now).first)
        #expect(session.isWorking)
    }

    // MARK: Shared helpers and monitor

    @Test func tailReadStartsAtACompleteLine() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("big.jsonl")
        let text = (0..<8000).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n"
        try write(text, to: file)
        let lines = AgentFiles.tailLines(file)
        #expect(lines.count > 0)
        #expect(lines.count < 8000)
        #expect(AgentFiles.object(lines[0].text) != nil)
        #expect(AgentFiles.object(lines.last!.text)?["n"] as? Int == 7999)
        #expect(lines[0].offset > 0)
    }

    @Test func missingToolFoldersGiveNothing() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date()
        #expect(ClaudeProvider(home: home).sessions(now: now).isEmpty)
        #expect(CodexProvider(home: home).sessions(now: now).isEmpty)
        #expect(AntigravityProvider(home: home).sessions(now: now).isEmpty)
    }

    @Test func corruptTimestampsAreRejected() throws {
        let now = Date()
        #expect(AgentFiles.date(1e300) == nil)
        #expect(AgentFiles.date(-1e300) == nil)
        #expect(AgentFiles.date(Double.nan) == nil)
        #expect(AgentFiles.date(-5) == nil)
        #expect(AgentFiles.date("0001-01-01T00:00:00Z") == nil)
        #expect(AgentFiles.date(ms(now + 2 * 86_400)) == nil)
        #expect(AgentFiles.date(ms(now)) != nil)
        #expect(AgentFiles.date(Int(now.timeIntervalSince1970)) != nil)
        #expect(AgentFiles.date(iso(now)) != nil)

        // A corrupt started_at falls back to the row's own timestamp instead of becoming the turn start.
        let rollout = CodexProvider.parse([AgentFiles.Line(offset: 0, text: json([
            "timestamp": iso(now), "type": "event_msg", "payload": ["type": "task_started", "started_at": 1e300],
        ]))])
        let opened = try #require(rollout.openSince)
        #expect(abs(opened.timeIntervalSince(now)) < 1)
    }

    @Test func commitDetectionMatchesOnlyGitCommitCommands() {
        for command in ["git commit -m fix", "cd repo && git commit -am x", "make; git commit",
                        "git -C ../app commit -m x", "git -c user.name=Me commit", "test -f x | git commit",
                        "echo ok\ngit commit", "git -c user.name=\"A B\" commit -m y"] {
            #expect(AgentFiles.isCommit(command), "\(command)")
        }
        for command in ["echo \"git commit\"", "grep 'git commit' log.txt", "rg \"git commit\" src",
                        "git log --grep=\"git commit\"", "git commit-tree abc", "echo git commit",
                        "git status && echo \"done; git commit\"", "xgit commit", ""] {
            #expect(!AgentFiles.isCommit(command), "\(command)")
        }
    }

    @Test func parentsComeBeforeSubagents() {
        func session(_ id: String, parent: String? = nil) -> AgentSession {
            AgentSession(id: id, tool: .claude, title: id, cwd: nil, parentID: parent, startedAt: Date(),
                         finishedAt: nil, lastActivity: Date(), events: [])
        }
        let ordered = AgentMonitor.ordered([session("child", parent: "parent"), session("other"), session("parent")])
        #expect(ordered.map(\.id) == ["other", "parent", "child"])
    }
}
