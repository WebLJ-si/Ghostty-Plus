import Foundation
import Testing
@testable import Ghostty

struct ShortcutTests {
    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: UUID().uuidString)!
    }

    @Test func parsesKindsAndDefaults() {
        let inputs = ShortcutTemplate.inputs(in: "git commit -m {{message}} {{a:file}} {{d:folder=.}} {{n=3}} {{t:text}}")
        #expect(inputs == [
            ShortcutInput(name: "message", kind: .text, defaultValue: nil),
            ShortcutInput(name: "a", kind: .file, defaultValue: nil),
            ShortcutInput(name: "d", kind: .folder, defaultValue: "."),
            ShortcutInput(name: "n", kind: .text, defaultValue: "3"),
            ShortcutInput(name: "t", kind: .text, defaultValue: nil),
        ])
    }

    @Test func malformedPlaceholdersStayLiteral() {
        let template = "echo ${VAR} {single} {{open {{ spaced }} {{x:bogus}} {{1bad}}"
        #expect(ShortcutTemplate.inputs(in: template).isEmpty)
        #expect(ShortcutTemplate.command(template, values: [:]) == template)
    }

    @Test func sameNameIsOneInputFilledEverywhere() {
        let template = "cp {{f}} {{f}}.bak"
        #expect(ShortcutTemplate.inputs(in: template).map(\.name) == ["f"])
        #expect(ShortcutTemplate.command(template, values: ["f": "a"]) == "cp a a.bak")
    }

    @Test func shellQuotingOfValues() {
        #expect(ShortcutTemplate.shellValue("notes.txt") == "notes.txt")
        #expect(ShortcutTemplate.shellValue("my file") == "'my file'")
        #expect(ShortcutTemplate.shellValue("it's") == #"'it'"'"'s'"#)
        #expect(ShortcutTemplate.shellValue("") == "''")
        #expect(ShortcutTemplate.shellValue("$HOME") == "'$HOME'")
        #expect(ShortcutTemplate.shellValue("-rf") == "'-rf'")
        #expect(ShortcutTemplate.shellValue("-") == "'-'")
        #expect(ShortcutTemplate.shellValue("~/Docs") == "'~/Docs'")
    }

    @Test func placeholdersInsideQuotesAreRefused() {
        let refused = [
            #"git commit -m "{{a}}""#,
            "git commit -m '{{a}}'",
            "echo `{{a}}`",
            #"echo "$(echo {{a}})""#,
            "echo $'{{a}}'",
            #"echo "x" '{{a}}'"#,
        ]
        for template in refused {
            #expect(ShortcutTemplate.unsafeReason(in: template) != nil, "\(template)")
            #expect(ShortcutTemplate.command(template, values: ["a": "x"]) == nil, "\(template)")
        }
    }

    @Test func placeholdersOutsideQuotesAreAllowed() {
        let allowed: [(String, String)] = [
            ("echo {{a}}", "echo x"),
            (#"echo \"{{a}}\""#, #"echo \"x\""#),
            ("echo $(echo {{a}})", "echo $(echo x)"),
            ("echo \"a\" {{a}}", "echo \"a\" x"),
        ]
        for (template, expected) in allowed {
            #expect(ShortcutTemplate.unsafeReason(in: template) == nil, "\(template)")
            #expect(ShortcutTemplate.command(template, values: ["a": "x"]) == expected, "\(template)")
        }
    }

    @Test func quotedPlaceholderNeverReachesTheShellUnquoted() {
        // The value would be quoted, but a quote context would let the quoting break out.
        #expect(ShortcutTemplate.command("git commit -m \"{{a}}\"", values: ["a": "$(touch /tmp/x)"]) == nil)
        #expect(ShortcutTemplate.command("echo {{a}}", values: ["a": "$(touch /tmp/x)"]) == "echo '$(touch /tmp/x)'")
    }

    @Test func quoteMessageNamesThePlaceholder() {
        #expect(ShortcutTemplate.unsafeReason(in: #"git commit -m "{{message}}""#)
            == "Remove the quotes around {{message}}; values are quoted automatically.")
    }

    @Test func heredocWithPlaceholderIsRefused() {
        #expect(ShortcutTemplate.unsafeReason(in: "cat <<EOF {{a}}") != nil)
        #expect(ShortcutTemplate.command("cat <<EOF {{a}}", values: ["a": "x"]) == nil)
        // Without a placeholder a heredoc is just text, as before.
        #expect(ShortcutTemplate.unsafeReason(in: "cat <<EOF") == nil)
    }

    @Test func valuesAreNeverRescanned() {
        let command = ShortcutTemplate.command("echo {{a}} {{b}}", values: ["a": "{{b}}", "b": "X"])
        #expect(command == "echo '{{b}}' X")
    }

    @Test func controlCharactersAndMissingValuesBlockCommand() {
        #expect(ShortcutTemplate.command("echo {{a}}", values: ["a": "x\u{15}ls\n"]) == nil)
        #expect(ShortcutTemplate.command("echo {{a}}", values: ["a": ""]) == nil)
        #expect(ShortcutTemplate.command("echo {{a}}", values: [:]) == nil)
        #expect(ShortcutTemplate.render("echo {{a}}", values: [:]) == "echo {{a}}")
    }

    @Test func storeRejectsBlankAndMultilineTemplates() {
        let store = ShortcutStore(defaults: makeDefaults())
        let before = store.shortcuts.count
        #expect(!store.add(name: "x", template: "   "))
        #expect(!store.add(name: "x", template: "ls\nrm -rf ~"))
        #expect(store.shortcuts.count == before)
    }

    @Test func blankNameFallsBackToTemplate() {
        let store = ShortcutStore(defaults: makeDefaults())
        #expect(store.add(name: " ", template: " make "))
        #expect(store.shortcuts.last?.name == "make")
        #expect(store.shortcuts.last?.template == "make")
    }

    @Test func startersSeededOnceAndNeverReadded() {
        let defaults = makeDefaults()
        let store = ShortcutStore(defaults: defaults)
        #expect(store.shortcuts.map(\.name) == ["Git commit", "Find in files"])
        store.remove(id: store.shortcuts[0].id)
        store.remove(id: store.shortcuts[0].id)
        let reloaded = ShortcutStore(defaults: defaults)
        #expect(reloaded.shortcuts.isEmpty)
    }

    @Test func persistsDefinitionsButNotValues() {
        let defaults = makeDefaults()
        let store = ShortcutStore(defaults: defaults)
        store.add(name: "Build", template: "make {{target=all}}")
        let shortcut = store.shortcuts[store.shortcuts.count - 1]
        store.remember(["target": "clean"], for: shortcut.id)

        let reloaded = ShortcutStore(defaults: defaults)
        #expect(reloaded.shortcuts.contains(shortcut))
        #expect(reloaded.initialValues(for: shortcut) == ["target": "all"])
        #expect(store.initialValues(for: shortcut) == ["target": "clean"])
    }

    @Test func moveDuplicateAndUpdate() {
        let store = ShortcutStore(defaults: makeDefaults())
        let first = store.shortcuts[0]
        store.move(id: first.id, by: 5)
        #expect(store.shortcuts.last?.id == first.id)
        store.duplicate(id: first.id)
        #expect(store.shortcuts.count == 3)
        var edited = first
        edited.template = "git status"
        #expect(store.update(edited))
        #expect(store.shortcuts.first { $0.id == first.id }?.template == "git status")
    }
}
