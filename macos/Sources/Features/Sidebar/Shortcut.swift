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

    /// The final command, or nil when an input is missing, empty or contains control characters.
    static func command(_ template: String, values: [String: String]) -> String? {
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
