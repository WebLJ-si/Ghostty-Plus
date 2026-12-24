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
        let paneFormat = "#{session_id}\t#{window_active}\t#{pane_active}\t#{pane_current_command}\t#{pane_current_path}\t\(paneEnd)"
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

        for line in panesOutput.split(separator: "\n") {
            guard line.hasSuffix("\t" + paneEnd) else { continue }
            let f = line.dropLast(paneEnd.count + 1).split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
            guard f.count == 5, let index = result.firstIndex(where: { $0.id == String(f[0]) }) else { continue }
            // Claude Code's binary is named after its version, so tmux reports e.g. "2.1.357".
            let isClaude = f[3].split(separator: ".").count == 3 && f[3].allSatisfy { $0.isNumber || $0 == "." }
            let command = isClaude ? "claude" : String(f[3])
            if !command.isEmpty, !result[index].commands.contains(command) {
                result[index].commands.append(command)
            }
            if f[1] == "1", f[2] == "1", result[index].path == nil, !f[4].isEmpty {
                result[index].path = String(f[4])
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
