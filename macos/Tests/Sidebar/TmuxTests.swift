import Foundation
import Testing
@testable import Ghostty

struct TmuxTests {
    /// Private server for the round trip. Never the user's default server.
    private static let socket = "ghosttytest"

    /// Runs tmux on the private socket to build fixtures. Output is discarded so a
    /// server forked by new-session cannot hold a pipe open.
    private func tmux(_ args: [String]) -> Int32 {
        guard let bin = Tmux.executable else { return -1 }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: bin)
        process.arguments = ["-u", "-L", Self.socket] + args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    // MARK: - Parsing

    @Test func parsesOddNamesAndPaths() {
        let sessions = [
            "$1\tplain\t1\t0\t1700000000\t1700000300",
            "$2\ta b \"c\" | d\t2\t1\t1700000000\t1700000900",
            "$3\tit's $(rm -rf x) \\ %\t1\t0\t1700000000\t1700000100",
            "$4\tcafé 日本\t1\t0\t1700000000\t1700000500",
        ].joined(separator: "\n")
        let panes = [
            "$1\t1\t1\tzsh\ttitle\t/Users/me/project",
            "$2\t1\t1\tnvim\ttitle\t/Users/me/my dir/with \"quotes\" and | bars",
            "$2\t1\t0\tclaude\ttitle\t/ignored",
            "$2\t0\t1\tzsh\ttitle\t/also/ignored",
            "$2\t1\t1\tzsh\ttitle\t/Users/me/my dir/with \"quotes\" and | bars",
            "$2\t1\t1\tnvim\ttitle\t/again",
            "$3\t1\t1\t\ttitle\t/tab\tinside/path",
            "$4\t1\t1\tzsh\ttitle\t/Users/me/café",
            "$9\t1\t1\tzsh\ttitle\t/orphan",
        ].map { $0 + "\tend" }.joined(separator: "\n")

        let parsed = Tmux.parse(sessions: sessions, panes: panes)

        // Newest activity first.
        #expect(parsed.map(\.id) == ["$2", "$4", "$1", "$3"])

        let two = parsed[0]
        #expect(two.name == "a b \"c\" | d")
        #expect(two.windows == 2)
        #expect(two.attached)
        #expect(two.path == "/Users/me/my dir/with \"quotes\" and | bars")
        #expect(two.commands == ["nvim", "claude", "zsh"])
        #expect(two.activity == Date(timeIntervalSince1970: 1700000900))
        #expect(two.created == Date(timeIntervalSince1970: 1700000000))

        #expect(parsed[1].name == "café 日本")
        #expect(parsed[1].path == "/Users/me/café")

        #expect(parsed[2].name == "plain")
        #expect(!parsed[2].attached)
        #expect(parsed[2].commands == ["zsh"])

        // A name with shell metacharacters stays a plain string, and a path containing
        // a tab keeps the tab (the path is the last field).
        #expect(parsed[3].name == "it's $(rm -rf x) \\ %")
        #expect(parsed[3].commands == [])
        #expect(parsed[3].path == "/tab\tinside/path")
    }

    @Test func parseDropsMalformedLines() {
        // A pane path with a newline splits its record: neither half has the end marker, so
        // the record is dropped rather than shown with a truncated path.
        let panes = "$1\t1\t1\tzsh\tt\t/Users/me/bad\ndir\tend\n$1\t1\t1\tvim\tt\t/ok\tend"
        let sessions = "$1\tname\t1\t0\t1700000000\t1700000000\n"
            + "garbage line\n"
            + "$x\tbad id\t1\t0\t1700000000\t1700000000\n"
            + "$2\tbad numbers\tx\t0\t1700000000\t1700000000"

        let parsed = Tmux.parse(sessions: sessions, panes: panes)

        #expect(parsed.map(\.id) == ["$1"])
        #expect(parsed[0].path == "/ok")
        #expect(parsed[0].commands == ["vim"])
        #expect(Tmux.parse(sessions: "", panes: "") == [])
    }

    // MARK: - Labels

    @Test func labels() {
        func label(_ command: String, _ title: String, _ session: String?) -> String {
            TabLabel.make(command: command, paneTitle: title, sessionName: session, folder: "/a/proj")
        }
        #expect(label("2.1.357", "✳ Fix the footer", "0") == "claude: Fix the footer")
        #expect(label("claude", "⠂ Claude Code", "3") == "claude: proj")
        #expect(label("claude", "✳ Claude Code", "work") == "claude: work")
        #expect(label("nvim", "MacBook.local", "2") == "nvim: proj")
        #expect(label("-zsh", "MacBook.local", "server") == "server")
        #expect(label("zsh", "", nil) == "proj")
    }

    @Test func agentPaneNamesTheSession() {
        let panes = "$1\t1\t1\tzsh\thost\t/a\tend\n$1\t0\t1\tclaude\t✳ Review\t/b\tend"
        let parsed = Tmux.parse(sessions: "$1\t0\t2\t0\t1700000000\t1700000000", panes: panes)
        #expect(parsed.first?.label == "claude: Review")
        #expect(parsed.first?.path == "/a")
    }

    // MARK: - Validation

    @Test func idValidation() {
        #expect(Tmux.isValidID("$0"))
        #expect(Tmux.isValidID("$3"))
        #expect(Tmux.isValidID("$123"))
        for bad in ["", "$", "3", "$3\n", "\n$3", "$3 ", "$-1", "$3; rm -rf ~", "$a", "%3", "$3'"] {
            #expect(!Tmux.isValidID(bad), "accepted \(bad.debugDescription)")
        }
    }

    @Test func newNameValidation() {
        for good in ["work", "my session_1-x", "A B"] {
            #expect(Tmux.isValidNewName(good), "rejected \(good)")
        }
        for bad in ["", "-x", "a.b", "a:b", "a'b", "a\"b", "a$(x)", "a;b", "a\nb", "a\tb", "a`b`", "é", "a/b"] {
            #expect(!Tmux.isValidNewName(bad), "accepted \(bad.debugDescription)")
        }
    }

    @Test func shellQuoteEscapesSingleQuotes() {
        #expect(Tmux.shellQuote("plain") == "'plain'")
        #expect(Tmux.shellQuote("it's") == "'it'\\''s'")
        #expect(Tmux.shellQuote("$(rm)") == "'$(rm)'")
    }

    @Test func invalidInputsReturnNilOrFalseWithoutRunningTmux() {
        #expect(Tmux.attachCommand(id: "$3; rm -rf ~", socket: Self.socket) == nil)
        #expect(Tmux.attachCommand(id: "3", socket: Self.socket) == nil)
        #expect(Tmux.newSessionCommand(name: "a.b", socket: Self.socket) == nil)
        #expect(Tmux.newSessionCommand(name: "a'b; touch /tmp/x", socket: Self.socket) == nil)
        #expect(Tmux.kill(id: "$3 -a", socket: Self.socket) == false)
    }

    // MARK: - Command strings

    @Test(.enabled(if: Tmux.executable != nil))
    func attachCommandQuotesIdAndBinary() throws {
        let bin = try #require(Tmux.executable)
        let line = try #require(Tmux.attachCommand(id: "$3", socket: nil))
        #expect(line.contains("'\(bin)' attach-session -t '$3'"))
        #expect(line.contains("'\(bin)' switch-client -t '$3'"))
        #expect(line.contains("$TMUX"))
        #expect(!line.contains("\n"))
    }

    @Test(.enabled(if: Tmux.executable != nil))
    func newSessionCommandNamedAndUnnamed() throws {
        let bin = try #require(Tmux.executable)
        let named = try #require(Tmux.newSessionCommand(name: "my work", socket: nil))
        #expect(named.contains("new-session -s 'my work'"))
        #expect(named.contains("switch-client"))
        #expect(named.contains("'\(bin)'"))
        #expect(!named.contains("\n"))

        let unnamed = try #require(Tmux.newSessionCommand(name: "", socket: nil))
        #expect(unnamed.contains("new-session;"))
        #expect(unnamed.contains("-P -F '#{session_id}'"))
    }

    @Test(.enabled(if: Tmux.executable != nil))
    func socketAppearsInCommands() throws {
        let line = try #require(Tmux.attachCommand(id: "$1", socket: "ghosttytest"))
        #expect(line.contains("-L 'ghosttytest' attach-session -t '$1'"))
    }

    @Test(.enabled(if: Tmux.executable != nil))
    func newSessionCommandInFolder() throws {
        let line = try #require(Tmux.newSessionCommand(name: "w", folder: "/a/it's #1", socket: nil))
        #expect(line.contains("-s 'w' -c '/a/it'\\''s ##1'"))
    }

    // MARK: - Round trip on a private server

    @Test(.enabled(if: Tmux.executable != nil))
    func roundTripCreateListKill() throws {
        defer { _ = tmux(["kill-server"]) }
        _ = tmux(["kill-server"])

        // No server yet: empty, not an error.
        #expect(Tmux.sessions(socket: Self.socket).isEmpty)

        let name = "ghostty test"
        #expect(tmux(["new-session", "-d", "-s", name, "-c", "/private/tmp"]) == 0)

        let listed = Tmux.sessions(socket: Self.socket)
        #expect(listed.count == 1)
        let session = try #require(listed.first)
        #expect(session.name == name)
        #expect(session.id.hasPrefix("$"))
        #expect(session.windows == 1)
        #expect(session.path == "/private/tmp")
        #expect(session.commands.count == 1)

        #expect(Tmux.kill(id: session.id, socket: Self.socket))
        #expect(Tmux.sessions(socket: Self.socket).isEmpty)
        // Killing a session that is already gone reports failure.
        #expect(!Tmux.kill(id: session.id, socket: Self.socket))
    }
}
