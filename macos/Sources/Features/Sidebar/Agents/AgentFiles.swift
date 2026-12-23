import Foundation

/// Helpers shared by the agent providers. Session files can be large and are written while we read
/// them, so reads stay bounded to the tail and malformed lines are skipped.
enum AgentFiles {
    /// Bytes read from the end of a transcript; the partial first line of a mid-file read is dropped.
    static let tailBytes = 64 * 1024
    static let maxTextLength = 200

    struct Stat: Equatable {
        let modified: Date
        let created: Date
        let size: Int
    }

    struct Line {
        /// Byte offset in the file. Stable across polls, so it can serve as an event id.
        let offset: Int
        let text: String
    }

    static func stat(_ url: URL) -> Stat? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attrs[.modificationDate] as? Date,
              let size = attrs[.size] as? NSNumber else { return nil }
        return Stat(modified: modified, created: attrs[.creationDate] as? Date ?? modified, size: size.intValue)
    }

    /// Entries directly inside `dir`; empty when the folder is missing.
    static func children(of dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    }

    /// Complete lines from the last `tailBytes` of the file, oldest first.
    static func tailLines(_ url: URL) -> [Line] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return [] }
        let start = end > UInt64(tailBytes) ? end - UInt64(tailBytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return [] }

        var ranges: [Range<Int>] = []
        var lineStart = 0
        for index in data.indices where data[index] == 10 {
            ranges.append(lineStart..<index)
            lineStart = index + 1
        }
        ranges.append(lineStart..<data.count)
        if start > 0, !ranges.isEmpty { ranges.removeFirst() }

        let base = Int(start)
        return ranges.compactMap { range in
            range.isEmpty ? nil : Line(offset: base + range.lowerBound, text: String(decoding: data[range], as: UTF8.self))
        }
    }

    /// First line of a file (session metadata is written first). Reads at most `limit` bytes.
    static func firstLine(_ url: URL, limit: Int = 1 << 20) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit) else { return nil }
        let end = data.firstIndex(of: 10) ?? data.endIndex
        return String(decoding: data[..<end], as: UTF8.self)
    }

    static func object(_ text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func readObject(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// ISO 8601 text, or a Unix time in milliseconds or seconds (told apart by size).
    /// Values outside 2000 ... now + 1 day are corrupt and give nil, so they never reach interval arithmetic.
    static func date(_ value: Any?) -> Date? {
        if let text = value as? String {
            return (isoFractional.date(from: text) ?? isoPlain.date(from: text)).flatMap(sane)
        }
        guard let number = value as? NSNumber else { return nil }
        let seconds = number.doubleValue
        return sane(Date(timeIntervalSince1970: seconds > 1e11 ? seconds / 1000 : seconds))
    }

    private static func sane(_ date: Date) -> Date? {
        let earliest = Date(timeIntervalSince1970: 946_684_800)
        return date >= earliest && date <= Date().addingTimeInterval(86_400) ? date : nil
    }

    /// Single line, trimmed, at most `maxTextLength` characters. Nil when nothing is left.
    static func oneLine(_ text: String?) -> String? {
        guard let text else { return nil }
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !flat.isEmpty else { return nil }
        return flat.count <= maxTextLength ? flat : String(flat.prefix(maxTextLength - 1)) + "…"
    }

    /// First non-empty string among `keys`.
    static func firstString(_ dict: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            if let text = oneLine(dict[key] as? String) { return text }
        }
        return nil
    }

    /// One event, or nil when there is no text. Text is "label: detail", whichever parts exist.
    static func event(id: String, kind: AgentEvent.Kind, label: String, detail: String, date: Date) -> AgentEvent? {
        let text = label.isEmpty ? detail : detail.isEmpty ? label : "\(label): \(detail)"
        guard let clipped = oneLine(text) else { return nil }
        return AgentEvent(id: id, kind: kind, text: clipped, date: date)
    }

    /// True when a shell command runs `git commit` as a command: at the start or after ; & | ( or a newline,
    /// with optional `-C dir` / `-c k=v`. Quoted text is blanked first, so `grep "git commit"` does not match.
    static func isCommit(_ command: String) -> Bool {
        let unquoted = command.replacingOccurrences(of: #""(?:\\.|[^"\\])*"|'[^']*'"#, with: "\"\"",
                                                    options: .regularExpression)
        return unquoted.range(of: #"(^|[;&|(\n])\s*git(\s+-C\s+\S+|\s+-c\s+\S+)*\s+commit(?![\w-])"#,
                              options: .regularExpression) != nil
    }

    static func folderName(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    /// Start time of a running process, from the kernel (sysctl KERN_PROC_PID). Nil when it cannot be read.
    static func processStart(_ pid: Int) -> Date? {
        guard pid > 0, pid <= Int(Int32.max) else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size >= MemoryLayout<kinfo_proc>.stride,
              info.kp_proc.p_pid == Int32(pid) else { return nil }
        let start = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }

    /// The `procStart` of a Claude session file, e.g. "Tue Dec 23 14:03:22 2026". The clock is UTC and the
    /// seconds are whole: checked against the kernel's start times on this machine.
    static func procStart(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter.date(from: text)
    }

    /// True when the process exists (EPERM means it exists but belongs to someone else).
    static func isAlive(_ pid: Int) -> Bool {
        guard pid > 0, pid <= Int(Int32.max) else { return false }
        return kill(pid_t(pid), 0) == 0 || errno == EPERM
    }
}

/// Parsed results per file. An entry is reused while its stat is unchanged, and dropped once a poll
/// stops asking for it. Pass a nil stamp for data that never changes.
final class AgentFileCache<Value> {
    private struct Entry {
        let stamp: AgentFiles.Stat?
        let value: Value
        var generation: Int
    }

    private var entries: [String: Entry] = [:]
    private var generation = 0
    private let lock = NSLock()

    func value(key: String, stamp: AgentFiles.Stat?, parse: () -> Value?) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        if var entry = entries[key], entry.stamp == stamp {
            entry.generation = generation
            entries[key] = entry
            return entry.value
        }
        guard let value = parse() else {
            entries[key] = nil
            return nil
        }
        entries[key] = Entry(stamp: stamp, value: value, generation: generation)
        return value
    }

    /// Call once at the end of every poll.
    func endPoll() {
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter { $0.value.generation == generation }
        generation += 1
    }
}
