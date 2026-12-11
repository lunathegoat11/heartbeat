import Foundation

// Reads how much of their AI plan someone has used, from the log files Claude Code and Codex keep on this Mac.
// Nothing is sent anywhere, no sign-in or token is needed, and message text is never read into memory beyond
// the one line being parsed.

/// Tokens counted the way plan limits roughly count them.
public struct TokenCount: Sendable, Equatable, Codable {
    public var input = 0
    public var output = 0
    public var cacheWrite = 0
    public var cacheRead = 0
    public var messages = 0

    public init(input: Int = 0, output: Int = 0, cacheWrite: Int = 0, cacheRead: Int = 0, messages: Int = 0) {
        self.input = input; self.output = output; self.cacheWrite = cacheWrite; self.cacheRead = cacheRead; self.messages = messages
    }

    /// "1.5M", "820K", "512".
    public static func short(_ value: Int) -> String {
        switch value {
        case 1_000_000...: String(format: "%.1fM", Double(value) / 1_000_000)
        case 10_000...: "\(value / 1000)K"
        case 1_000...: String(format: "%.1fK", Double(value) / 1000)
        default: "\(value)"
        }
    }

    /// Input, output and cache writes. Cache reads are far cheaper, so they're shown apart.
    public var total: Int { input + output + cacheWrite }

    static func + (a: TokenCount, b: TokenCount) -> TokenCount {
        TokenCount(input: a.input + b.input, output: a.output + b.output, cacheWrite: a.cacheWrite + b.cacheWrite,
                   cacheRead: a.cacheRead + b.cacheRead, messages: a.messages + b.messages)
    }
}

public struct ClaudeCodeUsage: Sendable, Equatable {
    /// Claude plans reset in 5-hour sessions that start with your first message.
    public var sessionStart: Date?
    public var sessionResets: Date?
    public var session = TokenCount()
    public var lastSevenDays = TokenCount()
    public var today = TokenCount()
    /// Tokens in the current session by model, e.g. "Opus 5.5".
    public var sessionByModel: [String: Int] = [:]
    public var found = false
    public var sessionActive: Bool { sessionResets.map { $0 > Date() } ?? false }
}

/// One of Codex's limit windows, as Codex itself reports it.
public struct CodexLimit: Sendable, Equatable, Codable {
    public var usedPercent: Double
    public var windowMinutes: Int?
    public var resets: Date?
}

public struct CodexUsage: Sendable, Equatable {
    /// The short window (usually 5 hours) and the weekly one.
    public var primary: CodexLimit?
    public var secondary: CodexLimit?
    public var reportedAt: Date?
    public var lastSevenDays = TokenCount()
    public var found = false
}

public struct AIUsageSnapshot: Sendable, Equatable {
    public var claudeCode = ClaudeCodeUsage()
    public var codex = CodexUsage()
}

public final class AIUsageReader: @unchecked Sendable {
    struct Entry { var date: Date; var model: String; var tokens: TokenCount; var key: String = "" }
    struct CodexEvent { var date: Date; var primary: CodexLimit?; var secondary: CodexLimit?; var tokens: TokenCount }

    private struct Cached<T> { var modified: Date; var size: Int; var items: [T] }
    private var claudeCache: [String: Cached<Entry>] = [:]
    private var codexCache: [String: Cached<CodexEvent>] = [:]
    private let lock = NSLock()
    private let home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    /// Re-reads only files that changed since last time.
    public func read(now: Date = Date()) -> AIUsageSnapshot {
        lock.lock(); defer { lock.unlock() }
        var snapshot = AIUsageSnapshot()

        let claudeFiles = claudeRoots().flatMap { files(in: $0, depth: 2) }
        var entries: [Entry] = []
        var seen = Set<String>()
        for file in claudeFiles {
            // Resumed sessions copy earlier replies into the new file; count each reply once.
            for entry in cached(file, &claudeCache, parse: Self.parseClaudeLines) where entry.key.isEmpty || seen.insert(entry.key).inserted {
                entries.append(entry)
            }
        }
        snapshot.claudeCode = Self.summarizeClaude(entries, now: now)
        snapshot.claudeCode.found = !claudeFiles.isEmpty

        let codexRoot = codexHome().appendingPathComponent("sessions")
        let codexFiles = files(in: codexRoot, depth: 4).filter {
            // Only the last 8 days matter; Codex names folders by date, but the modified time is simpler.
            ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                > now.addingTimeInterval(-8 * 86_400)
        }
        var events: [CodexEvent] = []
        for file in codexFiles { events += cached(file, &codexCache, parse: Self.parseCodexLines) }
        snapshot.codex = Self.summarizeCodex(events, now: now)
        snapshot.codex.found = FileManager.default.fileExists(atPath: codexRoot.path)
        return snapshot
    }

    // MARK: Files

    private func claudeRoots() -> [URL] {
        var roots: [URL] = []
        if let custom = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] {
            roots += custom.split(separator: ",").map { URL(fileURLWithPath: String($0)).appendingPathComponent("projects") }
        }
        roots.append(home.appendingPathComponent(".claude/projects"))
        roots.append(home.appendingPathComponent(".config/claude/projects"))
        return roots.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func codexHome() -> URL {
        if let custom = ProcessInfo.processInfo.environment["CODEX_HOME"] { return URL(fileURLWithPath: custom) }
        return home.appendingPathComponent(".codex")
    }

    private func files(in root: URL, depth: Int) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                             options: [.skipsHiddenFiles]) else { return [] }
        var result: [URL] = []
        for case let url as URL in enumerator {
            if enumerator.level > depth { enumerator.skipDescendants(); continue }
            if url.pathExtension == "jsonl" { result.append(url) }
        }
        return result
    }

    private func cached<T>(_ url: URL, _ cache: inout [String: Cached<T>], parse: (Data) -> [T]) -> [T] {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let modified = values?.contentModificationDate ?? .distantPast
        let size = values?.fileSize ?? 0
        if let hit = cache[url.path], hit.modified == modified, hit.size == size { return hit.items }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [] }
        let items = parse(data)
        cache[url.path] = Cached(modified: modified, size: size, items: items)
        return items
    }

    // MARK: Parsing

    nonisolated(unsafe) private static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    nonisolated(unsafe) private static let iso = ISO8601DateFormatter()

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        return isoFractional.date(from: text) ?? iso.date(from: text)
    }

    private static func lines(_ data: Data, containing marker: String, _ body: ([String: Any]) -> Void) {
        let markerBytes = Array(marker.utf8)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            var start = 0
            let count = raw.count
            while start < count {
                var end = start
                while end < count && base[end] != 0x0A { end += 1 }
                let line = UnsafeBufferPointer(start: base + start, count: end - start)
                // Skip lines without the marker before paying for JSON parsing.
                if contains(line, markerBytes),
                   let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] {
                    body(object)
                }
                start = end + 1
            }
        }
    }

    private static func contains(_ haystack: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool {
        guard needle.count <= haystack.count, let first = needle.first else { return false }
        var i = 0
        while i <= haystack.count - needle.count {
            if haystack[i] == first {
                var j = 1
                while j < needle.count && haystack[i + j] == needle[j] { j += 1 }
                if j == needle.count { return true }
            }
            i += 1
        }
        return false
    }

    static func parseClaudeLines(_ data: Data) -> [Entry] {
        var entries: [Entry] = []
        var seen = Set<String>()
        lines(data, containing: "\"usage\"") { object in
            guard object["type"] as? String == "assistant",
                  let message = object["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any],
                  let date = date(object["timestamp"] as? String) else { return }
            let model = message["model"] as? String ?? ""
            if model == "<synthetic>" { return }
            // A reply split over several lines repeats the same message id; count it once.
            let key = "\(message["id"] as? String ?? "")|\(object["requestId"] as? String ?? "")"
            if key != "|" { guard seen.insert(key).inserted else { return } }
            let tokens = TokenCount(input: usage["input_tokens"] as? Int ?? 0, output: usage["output_tokens"] as? Int ?? 0,
                                    cacheWrite: usage["cache_creation_input_tokens"] as? Int ?? 0,
                                    cacheRead: usage["cache_read_input_tokens"] as? Int ?? 0, messages: 1)
            entries.append(Entry(date: date, model: model, tokens: tokens, key: key == "|" ? "" : key))
        }
        return entries
    }

    static func parseCodexLines(_ data: Data) -> [CodexEvent] {
        var events: [CodexEvent] = []
        lines(data, containing: "\"token_count\"") { object in
            guard let payload = object["payload"] as? [String: Any], payload["type"] as? String == "token_count",
                  let date = date(object["timestamp"] as? String) else { return }
            var tokens = TokenCount()
            if let info = payload["info"] as? [String: Any], let last = info["last_token_usage"] as? [String: Any] {
                let cached = last["cached_input_tokens"] as? Int ?? 0
                tokens = TokenCount(input: max(0, (last["input_tokens"] as? Int ?? 0) - cached),
                                    output: last["output_tokens"] as? Int ?? 0, cacheRead: cached, messages: 1)
            }
            let limits = payload["rate_limits"] as? [String: Any]
            events.append(CodexEvent(date: date, primary: limit(limits?["primary"], at: date),
                                     secondary: limit(limits?["secondary"], at: date), tokens: tokens))
        }
        return events
    }

    private static func limit(_ value: Any?, at date: Date) -> CodexLimit? {
        guard let value = value as? [String: Any], let used = (value["used_percent"] as? NSNumber)?.doubleValue else { return nil }
        var resets: Date?
        if let at = (value["resets_at"] as? NSNumber)?.doubleValue {
            resets = Date(timeIntervalSince1970: at)
        } else if let seconds = (value["resets_in_seconds"] as? NSNumber)?.doubleValue {
            resets = date.addingTimeInterval(seconds)
        }
        return CodexLimit(usedPercent: used, windowMinutes: (value["window_minutes"] as? NSNumber)?.intValue, resets: resets)
    }

    // MARK: Summaries

    static func summarizeClaude(_ entries: [Entry], now: Date) -> ClaudeCodeUsage {
        var usage = ClaudeCodeUsage()
        let sorted = entries.sorted { $0.date < $1.date }
        let window: TimeInterval = 5 * 3600

        // Walk the 5-hour sessions: each starts at the hour of the first message after the last one ended.
        var start: Date?
        var last: Date?
        for entry in sorted where entry.date > now.addingTimeInterval(-2 * 86_400) {
            if let s = start, let l = last, entry.date < s.addingTimeInterval(window), entry.date.timeIntervalSince(l) < window {
                last = entry.date
                continue
            }
            start = Calendar.current.dateInterval(of: .hour, for: entry.date)?.start ?? entry.date
            last = entry.date
        }
        if let start, start.addingTimeInterval(window) > now {
            usage.sessionStart = start
            usage.sessionResets = start.addingTimeInterval(window)
            for entry in sorted where entry.date >= start {
                usage.session = usage.session + entry.tokens
                usage.sessionByModel[modelName(entry.model), default: 0] += entry.tokens.total
            }
        }
        let weekAgo = now.addingTimeInterval(-7 * 86_400)
        let midnight = Calendar.current.startOfDay(for: now)
        for entry in sorted where entry.date >= weekAgo {
            usage.lastSevenDays = usage.lastSevenDays + entry.tokens
            if entry.date >= midnight { usage.today = usage.today + entry.tokens }
        }
        return usage
    }

    static func summarizeCodex(_ events: [CodexEvent], now: Date) -> CodexUsage {
        var usage = CodexUsage()
        let sorted = events.sorted { $0.date < $1.date }
        if let latest = sorted.last(where: { $0.primary != nil || $0.secondary != nil }) {
            usage.reportedAt = latest.date
            // A window that has already reset since Codex last reported counts as empty.
            func current(_ limit: CodexLimit?) -> CodexLimit? {
                guard var limit else { return nil }
                if let resets = limit.resets, resets <= now { limit.usedPercent = 0; limit.resets = nil }
                return limit
            }
            usage.primary = current(latest.primary)
            usage.secondary = current(latest.secondary)
        }
        let weekAgo = now.addingTimeInterval(-7 * 86_400)
        for event in sorted where event.date >= weekAgo { usage.lastSevenDays = usage.lastSevenDays + event.tokens }
        return usage
    }

    /// "claude-opus-5-5-20261101" → "Opus 5.5".
    public static func modelName(_ id: String) -> String {
        let parts = id.split(separator: "-").map(String.init)
        guard parts.first == "claude", parts.count >= 2 else { return id.isEmpty ? "Unknown" : id }
        let family = parts[1].capitalized
        let version = parts.dropFirst(2).prefix { $0.count <= 2 && Int($0) != nil }
        return version.isEmpty ? family : "\(family) \(version.joined(separator: "."))"
    }
}
