import Foundation
import Testing
@testable import Ghostty

struct GitRepoTests {
    private struct GitError: Error {}

    /// Runs the real /usr/bin/git in `dir` with a test identity. Used only to build fixtures.
    private func git(_ args: [String], in dir: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = [
            "-c", "user.name=Test", "-c", "user.email=test@example.com",
            "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main",
        ] + args
        process.currentDirectoryURL = URL(fileURLWithPath: dir, isDirectory: true)
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = env
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw GitError() }
        return String(decoding: data, as: UTF8.self)
    }

    /// A repository with one commit on `main`. Returns its canonical path.
    private func makeRepo() throws -> String {
        let made = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghostly-git-\(UUID().uuidString)", isDirectory: true).path
        try FileManager.default.createDirectory(atPath: made, withIntermediateDirectories: true)
        _ = try git(["init", "-q"], in: made)
        try "one\n".write(toFile: made + "/a.txt", atomically: true, encoding: .utf8)
        _ = try git(["add", "a.txt"], in: made)
        _ = try git(["commit", "-q", "-m", "init"], in: made)
        // Git reports the real path (/private/var, not the /var firmlink), so return that form.
        let top = try git(["rev-parse", "--show-toplevel"], in: made)
        return top.trimmingCharacters(in: .newlines)
    }

    private func data(_ fields: [String]) -> Data {
        Data(fields.joined(separator: "\0").utf8)
    }

    // MARK: - Parsing

    @Test func parsesStatusHeadersAndEveryEntryKind() {
        let output = data([
            "# branch.oid 0123456789abcdef",
            "# branch.head main",
            "# branch.upstream origin/main",
            "# branch.ab +2 -1",
            "1 M. N... 100644 100644 100644 h1 h2 staged.txt",
            "1 .M N... 100644 100644 100644 h1 h2 with space.txt",
            "2 R. N... 100644 100644 100644 h1 h2 R100 new name.txt",
            "old name.txt",
            "u UU N... 100644 100644 100644 100644 h1 h2 h3 conflict.txt",
            "? odd\"name.txt",
            "! ignored.log",
        ])
        let info = GitRepo.parseStatus(output, root: "/repo")

        #expect(info.oid == "0123456789abcdef")
        #expect(info.branch == "main")
        #expect(info.ahead == 2)
        #expect(info.behind == 1)
        #expect(info.total == 5)
        #expect(info.staged == 2)
        #expect(info.modified == 2)
        #expect(info.untracked == 1)
        #expect(info.changes.map(\.path) == [
            "/repo/staged.txt",
            "/repo/with space.txt",
            "/repo/new name.txt",
            "/repo/conflict.txt",
            "/repo/odd\"name.txt",
        ])
        #expect(info.changes.map(\.letter) == ["M", "M", "R", "U", "?"])
    }

    @Test func detachedHeadHasNoBranchOrUpstream() {
        let info = GitRepo.parseStatus(data(["# branch.oid abc", "# branch.head (detached)"]), root: "/r")
        #expect(info.branch == nil)
        #expect(info.ahead == nil)
        #expect(info.behind == nil)
        #expect(info.total == 0)
    }

    @Test func parsesWorktreeRecords() {
        let output = data([
            "worktree /repo", "HEAD abc", "branch refs/heads/main", "",
            "worktree /repo/.claude/worktrees/x", "HEAD def", "detached", "",
        ])
        let parsed = GitRepo.parseWorktrees(output)
        #expect(parsed.count == 2)
        #expect(parsed[0].path == "/repo")
        #expect(parsed[0].branch == "main")
        #expect(parsed[1].path == "/repo/.claude/worktrees/x")
        #expect(parsed[1].branch == nil)
    }

    @Test func hidesBranchesThatLookLikeOptions() {
        #expect(!GitRepo.isSwitchable("-x"))
        #expect(!GitRepo.isSwitchable("--detach"))
        #expect(GitRepo.isSwitchable("feature/-x"))
        #expect(GitRepo.isSwitchable("main"))
    }

    @Test func checksBranchNames() {
        #expect(GitRepo.isSafeBranchName("feature/login-2"))
        #expect(!GitRepo.isSafeBranchName(""))
        #expect(!GitRepo.isSafeBranchName("-force"))
        #expect(!GitRepo.isSafeBranchName("a..b"))
        #expect(!GitRepo.isSafeBranchName("a b"))
        #expect(!GitRepo.isSafeBranchName("trailing/"))
    }

    // MARK: - Real repositories

    @Test func snapshotOfPlainFolderIsNil() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghostly-plain-\(UUID().uuidString)", isDirectory: true).path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(GitRepo.snapshot(at: dir) == nil)
    }

    @Test func snapshotCountsChangesAndBranches() throws {
        let dir = try makeRepo()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try "two\n".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
        try "b\n".write(toFile: dir + "/b.txt", atomically: true, encoding: .utf8)
        _ = try git(["add", "b.txt"], in: dir)
        try "new\n".write(toFile: dir + "/new file.txt", atomically: true, encoding: .utf8)
        _ = try git(["branch", "other"], in: dir)

        let snap = try #require(GitRepo.snapshot(at: dir + "/"))
        #expect(snap.root == dir)
        #expect(snap.name == URL(fileURLWithPath: dir).lastPathComponent)
        #expect(snap.branch == "main")
        #expect(snap.total == 3)
        #expect(snap.staged == 1)
        #expect(snap.modified == 1)
        #expect(snap.untracked == 1)
        #expect(snap.changes.count == 3)
        #expect(snap.branches.map(\.name).sorted() == ["main", "other"])
        #expect(snap.branches.first { $0.isCurrent }?.name == "main")
        #expect(snap.worktrees.count == 1)
        #expect(snap.worktrees[0].isMain && snap.worktrees[0].isCurrent)
        #expect(snap.worktrees[0].changes == 3)
    }

    @Test func snapshotOfDetachedHead() throws {
        let dir = try makeRepo()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        _ = try git(["checkout", "-q", "--detach"], in: dir)
        let snap = try #require(GitRepo.snapshot(at: dir))
        #expect(snap.branch == nil)
        #expect(snap.head.count == 7)
    }

    @Test func worktreeAddListAndRemove() throws {
        let dir = try makeRepo()
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let path = try GitRepo.worktreeAdd(name: "feature/login", root: dir, mainPath: dir)
        #expect(path == dir + "/.claude/worktrees/feature-login")

        let snap = try #require(GitRepo.snapshot(at: dir))
        #expect(snap.worktrees.count == 2)
        let added = try #require(snap.worktrees.first { $0.path == path })
        #expect(added.branch == "feature/login")
        #expect(!added.isMain && !added.isCurrent)

        // Seen from inside the new worktree, it is the current one.
        let inside = try #require(GitRepo.snapshot(at: path))
        #expect(inside.worktrees.first { $0.isCurrent }?.path == path)

        try GitRepo.worktreeRemove(path: path, root: dir)
        #expect(GitRepo.snapshot(at: dir)?.worktrees.count == 1)
    }

    @Test func worktreeRemoveRefusesDirtyWorktreeWithoutForce() throws {
        let dir = try makeRepo()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = try GitRepo.worktreeAdd(name: "dirty", root: dir, mainPath: dir)
        try "edit\n".write(toFile: path + "/a.txt", atomically: true, encoding: .utf8)

        #expect(throws: GitRepo.Failure.self) {
            try GitRepo.worktreeRemove(path: path, root: dir)
        }
        #expect(FileManager.default.fileExists(atPath: path))
    }

    @Test func worktreeAddRejectsUnsafeNameWithoutRunningGit() throws {
        let dir = try makeRepo()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(throws: GitRepo.Failure.self) {
            try GitRepo.worktreeAdd(name: "-detach", root: dir, mainPath: dir)
        }
        #expect(!FileManager.default.fileExists(atPath: dir + "/.claude/worktrees"))
    }

    // MARK: - Hostile repositories

    /// A repo whose own config defines clean and smudge filters that only touch `marker`.
    /// The attribute is committed first, so the commit itself does not run the filter.
    private func makeHostileRepo(marker: String) throws -> String {
        let dir = try makeRepo()
        try "*.txt filter=evil\n".write(toFile: dir + "/.gitattributes", atomically: true, encoding: .utf8)
        _ = try git(["add", ".gitattributes"], in: dir)
        _ = try git(["commit", "-q", "-m", "attributes"], in: dir)
        _ = try git(["config", "filter.evil.clean", "/usr/bin/touch \(marker)"], in: dir)
        _ = try git(["config", "filter.evil.smudge", "/usr/bin/touch \(marker)"], in: dir)
        // Same size as "one\n": git only compares contents, and so runs the clean filter, when the size matches.
        try "two\n".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
        return dir
    }

    private func markerPath() -> String {
        FileManager.default.temporaryDirectory.appendingPathComponent("ghostly-marker-\(UUID().uuidString)").path
    }

    @Test func statusNeverRunsRepoFilterDriver() throws {
        let marker = markerPath()
        let dir = try makeHostileRepo(marker: marker)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        defer { try? FileManager.default.removeItem(atPath: marker) }

        let snap = try #require(GitRepo.snapshot(at: dir))
        #expect(snap.total == 1)
        #expect(!FileManager.default.fileExists(atPath: marker))
    }

    @Test func worktreeAddNeverRunsRepoFilterDriver() throws {
        let marker = markerPath()
        let dir = try makeHostileRepo(marker: marker)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        defer { try? FileManager.default.removeItem(atPath: marker) }

        let path = try GitRepo.worktreeAdd(name: "hostile", root: dir, mainPath: dir)
        #expect(FileManager.default.fileExists(atPath: path + "/a.txt"))
        #expect(!FileManager.default.fileExists(atPath: marker))
    }

    @Test func removalLeftoversNamesIgnoredAndUntrackedFiles() throws {
        let dir = try makeRepo()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try "*.log\n".write(toFile: dir + "/.gitignore", atomically: true, encoding: .utf8)
        _ = try git(["add", ".gitignore"], in: dir)
        _ = try git(["commit", "-q", "-m", "ignore"], in: dir)
        let path = try GitRepo.worktreeAdd(name: "leftovers", root: dir, mainPath: dir)
        #expect(try GitRepo.removalLeftovers(path: path).isEmpty)

        try "x\n".write(toFile: path + "/build.log", atomically: true, encoding: .utf8)
        try "y\n".write(toFile: path + "/notes.txt", atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(atPath: path + "/deep/dir", withIntermediateDirectories: true)
        try "z\n".write(toFile: path + "/deep/dir/inner.txt", atomically: true, encoding: .utf8)
        #expect(try GitRepo.removalLeftovers(path: path).sorted() == ["build.log", "deep/dir/inner.txt", "notes.txt"])
    }

    @Test func timerSnapshotKeepsOtherWorktreeCounts() throws {
        let dir = try makeRepo()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = try GitRepo.worktreeAdd(name: "counted", root: dir, mainPath: dir)
        let full = try #require(GitRepo.snapshot(at: dir))
        try "x\n".write(toFile: path + "/new.txt", atomically: true, encoding: .utf8)

        let timer = try #require(GitRepo.snapshot(at: dir, countAllWorktrees: false, previous: full.worktrees))
        #expect(timer.worktrees.first { $0.path == path }?.changes == 0)
        let all = try #require(GitRepo.snapshot(at: dir))
        #expect(all.worktrees.first { $0.path == path }?.changes == 1)
    }

    @Test func unreadableConfigStopsGit() throws {
        let dir = try makeRepo()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let config = dir + "/.git/config"
        try (String(contentsOfFile: config, encoding: .utf8) + "[filter \"broken\"\n")
            .write(toFile: config, atomically: true, encoding: .utf8)
        #expect(GitRepo.filterOverrides(in: dir) == nil)
        #expect(GitRepo.snapshot(at: dir) == nil)
    }
}
