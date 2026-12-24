import Foundation

struct TmuxSession: Identifiable, Equatable {
    /// tmux session id such as "$3". Always target sessions by this, never by name.
    let id: String
    var name: String
    var windows: Int
    var attached: Bool
    var created: Date
    var activity: Date
    /// Working directory of the active pane.
    var path: String?
    /// Commands running in the session's panes, without duplicates.
    var commands: [String]
    /// The command and title of the pane that names the session: an agent's pane when there
    /// is one, the active pane otherwise.
    var command: String = ""
    var title: String = ""

    /// "claude: <what it works on>", see `TabLabel`.
    var label: String {
        TabLabel.make(command: command, paneTitle: title, sessionName: name, folder: path)
    }
}

/// Names a tab or a tmux session after what runs in it.
enum TabLabel {
    static let shells: Set<String> = ["zsh", "bash", "fish", "sh", "nu", "login", "tmux"]

    /// The name shown before the colon; nil for an idle shell.
    static func program(_ command: String) -> String? {
        var name = command.hasPrefix("-") ? String(command.dropFirst()) : command
        // Claude Code's binary is named after its version, e.g. "2.1.357".
        if name.split(separator: ".").count == 3, name.allSatisfy({ $0.isNumber || $0 == "." }) { name = "claude" }
        if name.hasPrefix("codex") { name = "codex" }
        if name == "agy" { name = "antigravity" }
        return name.isEmpty || shells.contains(name) ? nil : name
    }

    /// An agent's title without its spinner; nil when it says nothing about the work.
    static func topic(_ title: String) -> String? {
        let text = String(title.drop { c in
            c.isWhitespace || "✳✶✻✽✢·*".contains(c)
                || c.unicodeScalars.allSatisfy { (0x2800...0x28FF).contains($0.value) }
        }).trimmingCharacters(in: .whitespaces)
        let generic = ["claude", "claude code", "codex", "antigravity"]
        return text.isEmpty || generic.contains(text.lowercased()) ? nil : text
    }

    /// `program: name`. The name is the agent's own session title, else a tmux session name
    /// that someone chose (not tmux's numbers), else the folder.
    static func make(command: String, paneTitle: String, sessionName: String?, folder: String?) -> String {
        let program = program(command)
        // Other programs leave the pane title at the host name, so only agents' titles count.
        let topic = program.flatMap { AgentTool(rawValue: $0) } == nil ? nil : topic(paneTitle)
        let chosen = sessionName.flatMap { $0.allSatisfy(\.isNumber) ? nil : $0 }
        let folderName = folder.map { $0 == NSHomeDirectory() ? "~" : ($0 as NSString).lastPathComponent }
        guard let name = topic ?? chosen ?? folderName else { return program ?? sessionName ?? "Terminal" }
        return program.map { "\($0): \(name)" } ?? name
    }
}

/// Talks to the user's tmux server. All calls block, so run them off the main thread.
///
/// Output parsing: each record is one line of tab-separated fields. tmux rejects tabs and
/// newlines in session names, so the name sits in the middle and every other field is
/// fixed-format. A pane path may hold a newline, which splits its record; pane lines end with
/// a marker, so a split record is dropped instead of showing a truncated path.
/// shortcut: a pane path containing a newline shows no path, upgrade if tmux gains a safe
/// encoding for it (`#{q:}` keeps the raw newline).
enum Tmux {
    /// Path of the tmux binary, or nil when tmux is not installed.
    static var executable: String? {
        ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// All sessions, newest activity first. Empty when there is no server.
    static func sessions() -> [TmuxSession] { sessions(socket: nil) }

    /// Session id shown by each attached client, keyed by the client's process id.
    static func clients() -> [Int: String] {
        guard let listed = run(["list-clients", "-F", "#{client_pid}\t#{session_id}"], socket: nil),
              listed.status == 0 else { return [:] }
        var result: [Int: String] = [:]
        for line in listed.output.split(separator: "\n") {
            let f = line.split(separator: "\t")
            if f.count == 2, let pid = Int(f[0]) { result[pid] = String(f[1]) }
        }
        return result
    }

    /// Ends the session. Returns false when tmux refuses.
    static func kill(id: String) -> Bool { kill(id: id, socket: nil) }

    /// Shell line (without newline) that attaches the current terminal to the session.
    /// Inside tmux it switches the client instead, because nesting tmux in tmux is refused.
    static func attachCommand(id: String) -> String? { attachCommand(id: id, socket: nil) }

    /// Shell line that starts a new session, optionally with a name.
    /// Inside tmux it creates the session detached and switches the client to it.
    static func newSessionCommand(name: String, folder: String? = nil) -> String? {
        newSessionCommand(name: name, folder: folder, socket: nil)
    }

    // MARK: - Internals (socket is injectable so tests use a private server)

    static func sessions(socket: String?) -> [TmuxSession] {
        let sessionFormat = "#{session_id}\t#{session_name}\t#{session_windows}\t#{session_attached}\t#{session_created}\t#{session_activity}"
        guard let listed = run(["list-sessions", "-F", sessionFormat], socket: socket), listed.status == 0 else {
            return []
        }
        let paneFormat = "#{session_id}\t#{window_active}\t#{pane_active}\t#{pane_current_command}\t#{pane_title}\t#{pane_current_path}\t\(paneEnd)"
        // If the pane listing fails, keep the sessions and show them without commands or paths.
        let panes = run(["list-panes", "-a", "-F", paneFormat], socket: socket)
        return parse(sessions: listed.output, panes: panes?.output ?? "")
    }

    static func kill(id: String, socket: String?) -> Bool {
        guard isValidID(id), let result = run(["kill-session", "-t", id], socket: socket) else { return false }
        return result.status == 0
    }

    static func attachCommand(id: String, socket: String?) -> String? {
        guard isValidID(id), let tmux = tmuxCommand(socket: socket) else { return nil }
        let target = shellQuote(id)
        return "if [ -n \"$TMUX\" ]; then \(tmux) switch-client -t \(target); "
            + "else \(tmux) attach-session -t \(target); fi"
    }

    static func newSessionCommand(name: String, folder: String? = nil, socket: String?) -> String? {
        guard let tmux = tmuxCommand(socket: socket) else { return nil }
        // tmux expands formats in -c, so a "#" in the path is doubled.
        let start = folder.map { " -c " + shellQuote($0.replacingOccurrences(of: "#", with: "##")) } ?? ""
        if name.isEmpty {
            return "if [ -n \"$TMUX\" ]; then ghostty_tmux_id=$(\(tmux) new-session -d -P -F '#{session_id}'\(start)) "
                + "&& \(tmux) switch-client -t \"$ghostty_tmux_id\"; else \(tmux) new-session\(start); fi"
        }
        guard isValidNewName(name) else { return nil }
        let target = shellQuote(name)
        return "if [ -n \"$TMUX\" ]; then ghostty_tmux_id=$(\(tmux) new-session -d -P -F '#{session_id}' -s \(target)\(start)) "
            + "&& \(tmux) switch-client -t \"$ghostty_tmux_id\"; else \(tmux) new-session -s \(target)\(start); fi"
    }

    private static let paneEnd = "end"

    /// Parses `list-sessions` and `list-panes -a` output. Pure, so tests can feed it samples.
    static func parse(sessions sessionsOutput: String, panes panesOutput: String) -> [TmuxSession] {
        var result: [TmuxSession] = []
        for line in sessionsOutput.split(separator: "\n") {
            let f = line.split(separator: "\t", maxSplits: 5, omittingEmptySubsequences: false)
            guard f.count == 6, isValidID(String(f[0])),
                  let windows = Int(f[2]), let attached = Int(f[3]),
                  let created = TimeInterval(f[4]), let activity = TimeInterval(f[5]) else { continue }
            result.append(TmuxSession(
                id: String(f[0]),
                name: String(f[1]),
                windows: windows,
                attached: attached > 0,
                created: Date(timeIntervalSince1970: created),
                activity: Date(timeIntervalSince1970: activity),
                path: nil,
                commands: []
            ))
        }

        // How well each session's naming pane fits: an agent beats the active pane.
        var ranks: [String: Int] = [:]
        for line in panesOutput.split(separator: "\n") {
            guard line.hasSuffix("\t" + paneEnd) else { continue }
            let f = line.dropLast(paneEnd.count + 1).split(separator: "\t", maxSplits: 5, omittingEmptySubsequences: false)
            guard f.count == 6, let index = result.firstIndex(where: { $0.id == String(f[0]) }) else { continue }
            // Claude Code's binary is named after its version, so tmux reports e.g. "2.1.357".
            let program = TabLabel.program(String(f[3]))
            let command = program == "claude" ? "claude" : String(f[3])
            let active = f[1] == "1" && f[2] == "1"
            let isAgent = program.flatMap(AgentTool.init(rawValue:)) != nil
            let rank = (isAgent ? 4 : 0) + (active ? 2 : 0) + (f[1] == "1" ? 1 : 0) + 1
            if rank > ranks[result[index].id, default: 0] {
                ranks[result[index].id] = rank
                result[index].command = command
                result[index].title = String(f[4])
            }
            if !command.isEmpty, !result[index].commands.contains(command) {
                result[index].commands.append(command)
            }
            if active, result[index].path == nil, !f[5].isEmpty {
                result[index].path = String(f[5])
            }
        }

        return result.sorted {
            $0.activity != $1.activity ? $0.activity > $1.activity : $0.name < $1.name
        }
    }

    /// tmux ids are "$" followed by one or more ASCII digits. Checked by hand: a regex `$`
    /// also matches before a trailing newline, and that newline would reach the shell.
    static func isValidID(_ id: String) -> Bool {
        let digits = id.dropFirst()
        return id.first == "$" && !digits.isEmpty && digits.allSatisfy { ("0"..."9").contains($0) }
    }

    /// Names tmux accepts here: letters, digits, space, "-" and "_", not starting with "-".
    static func isValidNewName(_ name: String) -> Bool {
        !name.isEmpty && name.first != "-" && name.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "_")
        }
    }

    /// Quoted binary and optional socket, ready to put in a shell line.
    private static func tmuxCommand(socket: String?) -> String? {
        guard let bin = executable else { return nil }
        var command = shellQuote(bin)
        if let socket { command += " -L \(shellQuote(socket))" }
        return command
    }

    /// POSIX single-quoting: safe for any string.
    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Runs tmux directly (no shell) and returns its stdout. Nil when tmux is missing,
    /// cannot start, or runs past 3 seconds. Only use it for commands that start no server:
    /// a server forked from here would keep stdout open and stall the read.
    private static func run(_ args: [String], socket: String?) -> (status: Int32, output: String)? {
        guard let bin = executable else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: bin)
        process.arguments = ["-u"] + (socket.map { ["-L", $0] } ?? []) + args
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let stdout = Pipe()
        process.standardOutput = stdout
        do { try process.run() } catch { return nil }

        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: watchdog)
        // Read to end of file first: the pipe closes when tmux exits (or the watchdog kills it).
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()

        if process.terminationReason == .uncaughtSignal { return nil }
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
