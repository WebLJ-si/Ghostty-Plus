import Foundation

/// Read-only access to the git repository of a folder, for the sidebar Git panel.
///
/// The folder is untrusted (a download can carry a hostile `.git/config`), so every call goes
/// through `run(_:in:)`: /usr/bin/git directly without a shell, hooks and fsmonitor disabled,
/// no optional locks, no terminal prompts, a timeout, and capped output. Nothing here touches the
/// network. The only mutating calls are `worktreeAdd` and `worktreeRemove`, and only on request.
enum GitRepo {
    struct Change: Equatable, Sendable {
        /// Absolute path of the file.
        let path: String
        /// Two-letter porcelain XY code, `??` for untracked files.
        let code: String

        var isUntracked: Bool { code == "??" }

        /// One letter for the list. Worktree changes win over index changes.
        var letter: String {
            if isUntracked { return "?" }
            let y = code.last ?? "."
            return y != "." ? String(y) : String(code.first ?? "?")
        }
    }

    struct Worktree: Equatable, Sendable, Identifiable {
        let path: String
        /// Short branch name, nil when detached or bare.
        let branch: String?
        /// Number of changed entries in this worktree.
        let changes: Int
        let isMain: Bool
        let isCurrent: Bool

        var id: String { path }
        var name: String { URL(fileURLWithPath: path).lastPathComponent }
    }

    struct Branch: Equatable, Sendable, Identifiable {
        let name: String
        let isCurrent: Bool
        var id: String { name }
    }

    struct Snapshot: Equatable, Sendable {
        let root: String
        let name: String
        /// Nil when HEAD is detached.
        let branch: String?
        /// Short commit id, shown when detached.
        let head: String
        /// Nil when the branch has no upstream.
        let ahead: Int?
        let behind: Int?
        /// Total changed entries and how many of them are staged, modified and untracked.
        let total: Int
        let staged: Int
        let modified: Int
        let untracked: Int
        /// The first `changeLimit` entries.
        let changes: [Change]
        let worktrees: [Worktree]
        let branches: [Branch]
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let changeLimit = 50
    static let worktreeLimit = 20
    static let branchLimit = 100
    static let outputLimit = 4_000_000
    static let readTimeout: TimeInterval = 5
    /// Worktree add and remove write a whole checkout. Killing git mid-checkout leaves it corrupt.
    static let writeTimeout: TimeInterval = 300

    private static let configArgs = [
        "-c", "core.fsmonitor=false",
        "-c", "core.hooksPath=/dev/null",
        "-c", "core.quotepath=false",
        "-c", "core.sshCommand=false",
        "-c", "protocol.allow=never",
        "--no-optional-locks",
    ]

    /// `-c` overrides that disable every filter driver the repository defines itself, in its local
    /// config or, when `extensions.worktreeConfig` is on, its worktree config. Clean, smudge and
    /// process commands from a hostile `.git/config` would otherwise run during status and checkout.
    /// Global and system drivers are left alone, so a global git-lfs keeps working.
    /// Nil when the config cannot be read: the caller must then not run git at all.
    static func filterOverrides(in directory: String) -> [String]? {
        var scopes = ["--local"]
        let ext = run(["config", "--local", "--includes", "--bool", "extensions.worktreeConfig"], in: directory)
        switch ext.status {
        case 0: if ext.text?.trimmingCharacters(in: .newlines) == "true" { scopes.append("--worktree") }
        case 1: break
        default: return nil
        }

        var names = Set<String>()
        for scope in scopes {
            let out = run(["config", scope, "--includes", "--name-only", "--get-regexp", "^filter\\."],
                          in: directory)
            // Exit 1 means no filter keys in this scope; anything else means the config is unreadable.
            if out.status == 1 { continue }
            guard out.status == 0, let text = out.text else { return nil }
            for line in text.split(separator: "\n") {
                // "filter.<name>.<variable>", where <name> may itself contain dots.
                let key = line.dropFirst("filter.".count)
                if let dot = key.lastIndex(of: ".") { names.insert(String(key[..<dot])) }
            }
        }

        return names.sorted().flatMap { name in
            ["clean", "smudge", "process"].flatMap { ["-c", "filter.\(name).\($0)="] }
                + ["-c", "filter.\(name).required=false"]
        }
    }

    // MARK: - Reading

    /// Snapshot of the repository containing `path`, or nil when it is not inside a work tree.
    /// Blocks for up to a few timeouts, so call it off the main thread.
    /// `countAllWorktrees: false` (the timer) reads only this worktree and keeps the other change
    /// counts from `previous`. Reading every worktree is slow, so it happens on appear and on demand.
    static func snapshot(at path: String, countAllWorktrees: Bool = true, previous: [Worktree] = []) -> Snapshot? {
        guard let overrides = filterOverrides(in: path),
              let top = run(["rev-parse", "--show-toplevel"], in: path).text
        else { return nil }
        let root = top.trimmingCharacters(in: .newlines)
        guard !root.isEmpty,
              let statusOut = run(statusArgs, in: root, overrides: overrides).data
        else { return nil }

        let status = parseStatus(statusOut, root: root)
        let worktrees = listWorktrees(root: root, overrides: overrides, currentChanges: status.total,
                                      countAll: countAllWorktrees, previous: previous)
        let branches = listBranches(root: root)

        return Snapshot(
            root: root,
            name: URL(fileURLWithPath: root).lastPathComponent,
            branch: status.branch,
            head: String((status.oid ?? "").prefix(7)),
            ahead: status.ahead,
            behind: status.behind,
            total: status.total,
            staged: status.staged,
            modified: status.modified,
            untracked: status.untracked,
            changes: Array(status.changes.prefix(changeLimit)),
            worktrees: worktrees,
            branches: branches
        )
    }

    struct StatusInfo: Equatable {
        var oid: String?
        var branch: String?
        var ahead: Int?
        var behind: Int?
        var changes: [Change] = []
        var total = 0
        var staged = 0
        var modified = 0
        var untracked = 0
    }

    /// Parses `git status --porcelain=v2 -z --branch`. Paths come out absolute under `root`.
    static func parseStatus(_ output: Data, root: String) -> StatusInfo {
        var info = StatusInfo()
        let tokens = String(decoding: output, as: UTF8.self).split(separator: "\0")
        var i = 0
        while i < tokens.count {
            let line = tokens[i]
            i += 1
            if line.hasPrefix("# branch.oid ") {
                info.oid = String(line.dropFirst("# branch.oid ".count))
            } else if line.hasPrefix("# branch.head ") {
                let head = line.dropFirst("# branch.head ".count)
                info.branch = head == "(detached)" ? nil : String(head)
            } else if line.hasPrefix("# branch.ab ") {
                let parts = line.split(separator: " ")
                // git writes "+ahead -behind"; behind is stored as a positive count.
                if parts.count == 4 {
                    info.ahead = Int(parts[2])
                    info.behind = Int(parts[3]).map { -$0 }
                }
            } else if line.hasPrefix("1 ") || line.hasPrefix("2 ") || line.hasPrefix("u ") {
                // Fields before the path: "1" has 8, "2" has 9 (plus the score), "u" has 10.
                let kind = line.first!
                let fields = line.split(separator: " ", maxSplits: kind == "1" ? 8 : kind == "2" ? 9 : 10,
                                        omittingEmptySubsequences: false)
                guard fields.count > 1 else { continue }
                if kind == "2" { i += 1 }  // the original path of a rename follows as its own token
                let code = String(fields[1])
                let path = String(fields.last!)
                info.add(Change(path: root + "/" + path, code: code), unmerged: kind == "u")
            } else if line.hasPrefix("? ") {
                info.add(Change(path: root + "/" + String(line.dropFirst(2)), code: "??"))
            }
            // "!" (ignored) and unknown lines are skipped.
        }
        return info
    }

    /// Parses `git worktree list --porcelain -z`, which has no record separator but starts each
    /// record with a `worktree` token. The first record is the main worktree.
    static func parseWorktrees(_ output: Data) -> [(path: String, branch: String?)] {
        var result: [(path: String, branch: String?)] = []
        for token in String(decoding: output, as: UTF8.self).split(separator: "\0") {
            if token.hasPrefix("worktree ") {
                result.append((String(token.dropFirst("worktree ".count)), nil))
            } else if token.hasPrefix("branch refs/heads/"), !result.isEmpty {
                result[result.count - 1].branch = String(token.dropFirst("branch refs/heads/".count))
            }
        }
        return result
    }

    private static let statusArgs = ["status", "--porcelain=v2", "-z", "--branch", "--ignore-submodules=all"]

    private static func listWorktrees(root: String, overrides: [String], currentChanges: Int,
                                      countAll: Bool, previous: [Worktree]) -> [Worktree] {
        guard let data = run(["worktree", "list", "--porcelain", "-z"], in: root, overrides: overrides).data
        else { return [] }
        let current = canonical(root)
        return parseWorktrees(data).prefix(worktreeLimit).enumerated().map { index, entry in
            let isCurrent = canonical(entry.path) == current
            // The current worktree already has its status, so only the others are read again.
            var changes = currentChanges
            if !isCurrent && !countAll {
                changes = previous.first { $0.path == entry.path }?.changes ?? 0
            } else if !isCurrent {
                changes = filterOverrides(in: entry.path).flatMap { own in
                    run(statusArgs, in: entry.path, overrides: own).data
                        .map { parseStatus($0, root: entry.path).total }
                } ?? 0
            }
            return Worktree(path: entry.path, branch: entry.branch, changes: changes,
                            isMain: index == 0, isCurrent: isCurrent)
        }
    }

    private static func listBranches(root: String) -> [Branch] {
        let format = "--format=%(HEAD)%00%(refname:short)"
        guard let data = run(["for-each-ref", "--sort=-committerdate", "--count=\(branchLimit)",
                              format, "refs/heads"], in: root).data
        else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\0", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, isSwitchable(String(parts[1])) else { return nil }
            return Branch(name: String(parts[1]), isCurrent: parts[0] == "*")
        }
    }

    /// `git switch NAME` has no reliable `--`, so a name that starts with a dash would be read as an
    /// option. Such branches are hidden from the list.
    static func isSwitchable(_ name: String) -> Bool { !name.hasPrefix("-") }

    // MARK: - Writing (only on explicit user action)

    /// Creates `<main>/.claude/worktrees/<name>` on a new branch `name`, the folder Claude Code uses.
    /// Returns the new worktree path. Never passes --force.
    static func worktreeAdd(name: String, root: String, mainPath: String) throws -> String {
        guard isSafeBranchName(name) else {
            throw Failure(message: "Use letters, digits, dots, dashes, underscores and slashes.")
        }
        let folder = name.replacingOccurrences(of: "/", with: "-")
        let base = mainPath + "/.claude/worktrees"
        let path = base + "/" + folder
        guard !FileManager.default.fileExists(atPath: path) else {
            throw Failure(message: "A folder named \(folder) already exists.")
        }
        do {
            try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        } catch {
            throw Failure(message: error.localizedDescription)
        }
        guard let overrides = filterOverrides(in: root) else {
            throw Failure(message: "Could not read this repository's git config.")
        }
        let result = run(["worktree", "add", "-b", name, path], in: root, overrides: overrides,
                         timeout: writeTimeout)
        guard result.status == 0 else { throw Failure(message: result.errorText) }
        return path
    }

    /// Ignored and untracked entries in a worktree. `git worktree remove` deletes them without asking,
    /// so the UI names them before the user confirms. Every file is listed, not just directories.
    static func removalLeftovers(path: String) throws -> [String] {
        guard let overrides = filterOverrides(in: path) else {
            throw Failure(message: "Could not read this worktree's git config.")
        }
        let result = run(["status", "--porcelain", "--ignored", "-z", "--ignore-submodules=all"], in: path,
                         overrides: overrides + ["-c", "status.showUntrackedFiles=all"])
        guard result.status == 0, let data = result.data else { throw Failure(message: result.errorText) }
        var names: [String] = []
        let tokens = String(decoding: data, as: UTF8.self).split(separator: "\0")
        var i = 0
        while i < tokens.count {
            let entry = tokens[i]
            i += 1
            // "XY path" entries: "??" is untracked, "!!" is ignored. A rename or copy is followed by its source path.
            if entry.hasPrefix("!! ") || entry.hasPrefix("?? ") {
                names.append(String(entry.dropFirst(3)))
            } else if entry.first == "R" || entry.first == "C" {
                i += 1
            }
        }
        return names
    }

    /// Removes a linked worktree. Git refuses dirty or locked worktrees, and so do we: no --force.
    static func worktreeRemove(path: String, root: String) throws {
        guard let overrides = filterOverrides(in: root) else {
            throw Failure(message: "Could not read this repository's git config.")
        }
        let result = run(["worktree", "remove", path], in: root, overrides: overrides, timeout: writeTimeout)
        guard result.status == 0 else { throw Failure(message: result.errorText) }
    }

    /// Letters, digits, `._/-`, not starting with a dash and without `..` (git checks the rest).
    static func isSafeBranchName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") && !name.hasPrefix("/") && !name.hasSuffix("/")
            && !name.contains("..") && !name.contains("//")
            && name.allSatisfy { $0.isLetter || $0.isNumber || "._/-".contains($0) }
    }

    // MARK: - Running git

    /// Git runs on its own queue, so waiting on a process never ties up Swift's cooperative pool.
    private static let queue = DispatchQueue(label: "Ghostty.GitRepo", qos: .utility, attributes: .concurrent)

    /// Runs blocking git work on the git queue and resumes the caller with its result.
    static func perform<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    struct Output {
        let status: Int32
        let data: Data?
        let stderr: String

        var text: String? { data.map { String(decoding: $0, as: UTF8.self) } }
        var errorText: String {
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "git failed (exit \(status))." : trimmed
        }
    }

    /// Runs git in `directory`. `data` is nil if git could not start, timed out or failed.
    static func run(_ args: [String], in directory: String, overrides: [String] = [],
                    timeout: TimeInterval = readTimeout) -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = configArgs + overrides + args
        process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        // Drop every GIT_* variable (GIT_DIR, GIT_CONFIG_*, GIT_EXTERNAL_DIFF...) so the user's
        // environment cannot point git at another repository or add commands.
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_NO_LAZY_FETCH"] = "1"
        env["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = env
        process.standardInput = FileHandle.nullDevice

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        let outCollector = Collector(limit: outputLimit)
        let errCollector = Collector(limit: 64_000)
        let drained = DispatchGroup()

        do {
            try process.run()
        } catch {
            return Output(status: -1, data: nil, stderr: error.localizedDescription)
        }

        // Readers run beside the process so a full pipe cannot block git. Past the limit the
        // bytes are read and dropped, so git never stalls on a full pipe.
        for (handle, collector) in [(stdout.fileHandleForReading, outCollector),
                                    (stderr.fileHandleForReading, errCollector)] {
            drained.enter()
            // A dedicated thread, not a shared queue: a reader that starts late loses git's output.
            Thread.detachNewThread {
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    collector.append(chunk)
                }
                drained.leave()
            }
        }

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            _ = exited.wait(timeout: .now() + 1)
        }
        // Partial output must never look like success: an empty filter list would run repo filters.
        if drained.wait(timeout: .now() + timeout) == .timedOut { timedOut = true }

        guard !timedOut, process.terminationStatus == 0 else {
            return Output(status: timedOut ? -2 : process.terminationStatus, data: nil,
                          stderr: errCollector.value.utf8String)
        }
        return Output(status: 0, data: outCollector.value, stderr: errCollector.value.utf8String)
    }

    private static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}

private extension GitRepo.StatusInfo {
    /// Unmerged entries count as modified only, never as staged.
    mutating func add(_ change: GitRepo.Change, unmerged: Bool = false) {
        total += 1
        changes.append(change)
        if change.isUntracked {
            untracked += 1
            return
        }
        let x = change.code.first ?? "."
        let y = change.code.last ?? "."
        if x != ".", !unmerged { staged += 1 }
        if y != "." || unmerged { modified += 1 }
    }
}

private extension Data {
    var utf8String: String { String(decoding: self, as: UTF8.self) }
}

/// Thread-safe byte buffer with a cap. Bytes past the cap are dropped.
private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var buffer = Data()

    init(limit: Int) { self.limit = limit }

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        let room = limit - buffer.count
        if room > 0 { buffer.append(chunk.prefix(room)) }
    }

    var value: Data {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}
