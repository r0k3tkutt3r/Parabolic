import Foundation
import Observation

/// One model call's tokens: input (cached or not) plus output, as the harness logged it.
public struct TokenRecord: Sendable, Equatable {
    public var id: String
    public var date: Date
    public var tokens: Int
    public var harness: HarnessKind
}

public enum TokenWindow: String, CaseIterable, Sendable {
    case today, week, month, all

    /// Where the window starts: local midnight today, 6 or 29 days before that, or never.
    public func start(now: Date = .now, calendar: Calendar = .current) -> Date? {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .today: return today
        case .week: return calendar.date(byAdding: .day, value: -6, to: today)
        case .month: return calendar.date(byAdding: .day, value: -29, to: today)
        case .all: return nil
        }
    }
}

/// Reads token usage from the logs each harness writes for every session, Parabolic's agents
/// and direct CLI use alike: Claude Code's `projects/**/*.jsonl` and Codex's `sessions/**/*.jsonl`.
public enum TokenLogs {
    public static func claudeRoot(_ env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let base = env["CLAUDE_CONFIG_DIR"].map { URL(filePath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude")
        return base.appending(path: "projects")
    }

    public static func codexRoot(_ env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let base = env["CODEX_HOME"].map { URL(filePath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex")
        return base.appending(path: "sessions")
    }

    /// Claude writes one line per content block, each repeating the message's usage, so a
    /// message id can appear many times; callers count each id once.
    public static func claudeRecords(_ data: Data) -> [TokenRecord] {
        lines(of: data, containing: #""usage""#).compactMap { line in
            guard let entry = try? JSONDecoder().decode(ClaudeEntry.self, from: line),
                  entry.type == "assistant", let message = entry.message, let id = message.id,
                  let usage = message.usage, let date = parse(entry.timestamp) else { return nil }
            let tokens = (usage.input_tokens ?? 0) + (usage.cache_creation_input_tokens ?? 0)
                + (usage.cache_read_input_tokens ?? 0) + (usage.output_tokens ?? 0)
            return TokenRecord(id: id, date: date, tokens: tokens, harness: .claude)
        }
    }

    /// Codex logs a running total after each call; a call's tokens are the rise since the last one.
    public static func codexRecords(_ data: Data, file: String) -> [TokenRecord] {
        var last = 0
        var records: [TokenRecord] = []
        for (index, line) in lines(of: data, containing: #""token_count""#).enumerated() {
            guard let entry = try? JSONDecoder().decode(CodexEntry.self, from: line),
                  entry.payload?.type == "token_count",
                  let total = entry.payload?.info?.total_token_usage?.total_tokens,
                  let date = parse(entry.timestamp) else { continue }
            let delta = total >= last ? total - last : total
            last = total
            if delta > 0 { records.append(TokenRecord(id: "\(file)#\(index)", date: date, tokens: delta, harness: .codex)) }
        }
        return records
    }

    private static func lines(of data: Data, containing marker: String) -> [Data] {
        let needle = Data(marker.utf8)
        return data.split(separator: UInt8(ascii: "\n")).filter { $0.range(of: needle) != nil }
    }

    private static func parse(_ timestamp: String?) -> Date? {
        guard let timestamp else { return nil }
        return (try? Date(timestamp, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))
            ?? (try? Date(timestamp, strategy: .iso8601))
    }

    private struct ClaudeEntry: Decodable {
        var type: String?
        var timestamp: String?
        var message: Message?
        struct Message: Decodable {
            var id: String?
            var usage: Usage?
        }
        struct Usage: Decodable {
            var input_tokens: Int?
            var cache_creation_input_tokens: Int?
            var cache_read_input_tokens: Int?
            var output_tokens: Int?
        }
    }

    private struct CodexEntry: Decodable {
        var timestamp: String?
        var payload: Payload?
        struct Payload: Decodable {
            var type: String?
            var info: Info?
        }
        struct Info: Decodable { var total_token_usage: Total? }
        struct Total: Decodable { var total_tokens: Int? }
    }
}

/// Totals over every harness log, rescanning only files whose size or date changed.
@MainActor @Observable
public final class TokenUsage {
    public static let shared = TokenUsage(claude: TokenLogs.claudeRoot(), codex: TokenLogs.codexRoot())

    public private(set) var records: [TokenRecord] = []
    public private(set) var hasLoaded = false
    @ObservationIgnored private let scanner: Scanner
    @ObservationIgnored private var isRefreshing = false

    public init(claude: URL, codex: URL) {
        scanner = Scanner(claude: claude, codex: codex)
    }

    public func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let fresh = await scanner.scan()
        if fresh != records { records = fresh }
        hasLoaded = true
    }

    public func totals(in window: TokenWindow, now: Date = .now) -> [HarnessKind: Int] {
        let start = window.start(now: now)
        var totals: [HarnessKind: Int] = [:]
        for record in records where start.map({ record.date >= $0 }) ?? true {
            totals[record.harness, default: 0] += record.tokens
        }
        return totals
    }

    private actor Scanner {
        let claude: URL
        let codex: URL
        private var cache: [URL: (stamp: Stamp, records: [TokenRecord])] = [:]

        struct Stamp: Equatable { var size: Int; var modified: Date }

        init(claude: URL, codex: URL) { self.claude = claude; self.codex = codex }

        func scan() -> [TokenRecord] {
            var seen: Set<URL> = []
            for (root, isClaude) in [(claude, true), (codex, false)] {
                for (url, stamp) in Self.logs(under: root) {
                    seen.insert(url)
                    if cache[url]?.stamp == stamp { continue }
                    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
                    let records = isClaude ? TokenLogs.claudeRecords(data)
                                           : TokenLogs.codexRecords(data, file: url.path)
                    cache[url] = (stamp, records)
                }
            }
            cache = cache.filter { seen.contains($0.key) }
            var ids: Set<String> = []
            return cache.keys.sorted { $0.path < $1.path }
                .flatMap { cache[$0]!.records }
                .filter { ids.insert($0.id).inserted }
        }

        private static func logs(under root: URL) -> [(URL, Stamp)] {
            let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
            var found: [(URL, Stamp)] = []
            for case let url as URL in walker where url.pathExtension == "jsonl" {
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                found.append((url, Stamp(size: values.fileSize ?? 0, modified: values.contentModificationDate ?? .distantPast)))
            }
            return found
        }
    }
}
