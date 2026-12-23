import Foundation

/// A saved command template. Its placeholders become inputs; see `ShortcutTemplate`.
struct Shortcut: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var template: String
}

enum ShortcutInputKind: String, Codable, CaseIterable {
    case text, file, folder
}

struct ShortcutInput: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let kind: ShortcutInputKind
    let defaultValue: String?

    var summary: String {
        var text = "\(name): \(kind.rawValue)"
        if let defaultValue { text += ", default \(defaultValue)" }
        return text
    }
}

/// Parses and fills `{{...}}` placeholders. The template is trusted (the user typed it), but
/// input values are not: every value is quoted for the shell and checked for control characters.
enum ShortcutTemplate {
    /// `{{name}}`, `{{name:file}}`, `{{name:folder}}`, `{{name=default}}`, `{{name:folder=.}}`.
    /// Anything else (`${VAR}`, `{single}`, unclosed `{{`) does not match and stays literal.
    private static let placeholder = /\{\{([A-Za-z_][A-Za-z0-9_]*)(?::(text|file|folder))?(?:=([^{}\n]*))?\}\}/

    /// One input per distinct name, in order of first appearance. The first occurrence sets kind and default.
    static func inputs(in template: String) -> [ShortcutInput] {
        var seen = Set<String>()
        var result: [ShortcutInput] = []
        for match in template.matches(of: placeholder) {
            let name = String(match.1)
            guard seen.insert(name).inserted else { continue }
            let kind = match.2.flatMap { ShortcutInputKind(rawValue: String($0)) } ?? .text
            result.append(ShortcutInput(name: name, kind: kind, defaultValue: match.3.map { String($0) }))
        }
        return result
    }

    /// Why the template cannot be run safely, or nil when it can. A quoted value is safe in plain
    /// text and in `$(...)`, but inside quotes or backticks the quoting closes or the value runs
    /// as code. Heredoc bodies are refused outright.
    static func unsafeReason(in template: String) -> String? {
        let matches = template.matches(of: placeholder)
        guard !matches.isEmpty else { return nil }
        if template.contains("<<") {
            return "Placeholders can not be used in a command with a heredoc (<<)."
        }
        var spans: [String.Index: (end: String.Index, name: String)] = [:]
        for match in matches { spans[match.range.lowerBound] = (match.range.upperBound, String(match.1)) }

        var stack: [ShellContext] = []
        var escaped = false
        var i = template.startIndex
        while i < template.endIndex {
            if let span = spans[i] {
                if stack.contains(where: \.isQuote) {
                    return "Remove the quotes around {{\(span.name)}}; values are quoted automatically."
                }
                i = span.end
                continue
            }
            let c = template[i]
            i = template.index(after: i)
            if escaped { escaped = false; continue }
            let next = i < template.endIndex ? template[i] : nil
            switch stack.last {
            case .single:
                if c == "'" { stack.removeLast() }
            case .ansiC:
                if c == "\\" { escaped = true } else if c == "'" { stack.removeLast() }
            case .double:
                if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    stack.removeLast()
                } else if c == "`" {
                    stack.append(.backtick)
                } else if c == "$", next == "(" {
                    stack.append(.commandSub)
                    i = template.index(after: i)
                }
            default:
                if c == "\\" {
                    escaped = true
                } else if c == "'" {
                    stack.append(.single)
                } else if c == "\"" {
                    stack.append(.double)
                } else if c == "`" {
                    if stack.last == .backtick { stack.removeLast() } else { stack.append(.backtick) }
                } else if c == "$", next == "'" {
                    stack.append(.ansiC)
                    i = template.index(after: i)
                } else if c == "$", next == "(" {
                    stack.append(.commandSub)
                    i = template.index(after: i)
                } else if c == "(" {
                    stack.append(.paren)
                } else if c == ")", stack.last == .paren || stack.last == .commandSub {
                    stack.removeLast()
                }
            }
        }
        return nil
    }

    /// Open syntax that a placeholder can sit inside. Quotes are the ones that matter.
    private enum ShellContext {
        case paren, commandSub, single, double, backtick, ansiC

        var isQuote: Bool {
            switch self {
            case .single, .double, .backtick, .ansiC: true
            case .paren, .commandSub: false
            }
        }
    }

    /// The final command, or nil when an input is missing, empty, contains control characters,
    /// or the template is unsafe (see `unsafeReason`).
    static func command(_ template: String, values: [String: String]) -> String? {
        guard unsafeReason(in: template) == nil else { return nil }
        for input in inputs(in: template) {
            guard let value = values[input.name], !value.isEmpty,
                  !Ghostty.Shell.containsControlCharacters(value) else { return nil }
        }
        return render(template, values: values)
    }

    /// Replaces every placeholder with its quoted value in a single pass, so a value that
    /// contains `{{other}}` is never expanded. Placeholders without a value stay as written.
    static func render(_ template: String, values: [String: String]) -> String {
        var output = ""
        var cursor = template.startIndex
        for match in template.matches(of: placeholder) {
            output += template[cursor..<match.range.lowerBound]
            if let value = values[String(match.1)] {
                output += shellValue(value)
            } else {
                output += match.0
            }
            cursor = match.range.upperBound
        }
        output += template[cursor...]
        return output
    }

    /// `Shell.quote` leaves a leading `-` bare, which a command reads as an option. Quote it
    /// explicitly so the value reaches the program as literal text. `~` is already quoted by
    /// `Shell.quote`, so it stays literal too.
    static func shellValue(_ value: String) -> String {
        guard value.hasPrefix("-") || value.hasPrefix("~") else { return Ghostty.Shell.quote(value) }
        return "'" + value.replacingOccurrences(of: "'", with: #"'"'"'"#) + "'"
    }
}
