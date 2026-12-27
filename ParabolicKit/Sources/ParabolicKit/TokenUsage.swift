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

    /// Few lines match in logs that run to gigabytes, so this finds the marker first and looks for
    /// line breaks only around it.
    private static func lines(of data: Data, containing marker: String) -> [Data] {
        let newline = UInt8(ascii: "\n")
        return data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return [] }
            var lines: [Data] = []
            var start = 0
            while let hit = memmem(base + start, bytes.count - start, marker, marker.utf8.count) {
                let match = UnsafeRawPointer(hit) - base
                let lower = bytes[start..<match].lastIndex(of: newline).map { $0 + 1 } ?? start
                let upper = memchr(hit, Int32(newline), bytes.count - match).map { UnsafeRawPointer($0) - base } ?? bytes.count
                lines.append(data[data.startIndex + lower ..< data.startIndex + upper])
                start = upper
            }
            return lines
        }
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

/// Totals over every harness log, rescanning only files whose size or date changed. What each file
/// held is kept in `tokens.json`, so a launch starts from the last count instead of reading every log.
@MainActor @Observable
public final class TokenUsage {
    public static let shared = TokenUsage(claude: TokenLogs.claudeRoot(), codex: TokenLogs.codexRoot(),
                                          file: AgentStore.defaultRoot.appending(path: "tokens.json"))

    public private(set) var records: [TokenRecord]
    public private(set) var hasLoaded: Bool
    @ObservationIgnored private let scanner: Scanner
    @ObservationIgnored private var isRefreshing = false

    /// Reads `file` right here, so the first frame already has a count to show.
    public init(claude: URL, codex: URL, file: URL) {
        let saved = Snapshot(from: file)
        records = saved?.records ?? []
        hasLoaded = saved != nil
        scanner = Scanner(claude: claude, codex: codex, file: file, snapshot: saved ?? Snapshot())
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

    private struct Stamp: Codable, Equatable { var size: Int; var modified: Date }

    /// One log's calls. Kept as columns, which decode twice as fast at launch as records do.
    private struct Log: Codable {
        let stamp: Stamp
        let harness: HarnessKind
        private let ids: [String]
        private let dates: [Date]
        private let tokens: [Int]

        init(stamp: Stamp, harness: HarnessKind, records: [TokenRecord]) {
            self.stamp = stamp
            self.harness = harness
            var seen: Set<String> = []
            let calls = records.filter { seen.insert($0.id).inserted }
            ids = calls.map(\.id)
            dates = calls.map(\.date)
            tokens = calls.map(\.tokens)
        }

        var records: [TokenRecord] {
            zip(ids, zip(dates, tokens)).map { TokenRecord(id: $0, date: $1.0, tokens: $1.1, harness: harness) }
        }
    }

    private struct Snapshot: Codable {
        /// Raise this when logs are counted differently, so that saved counts are thrown away.
        static let currentVersion = 1
        var version = currentVersion
        var logs: [String: Log] = [:]

        init() {}

        init?(from file: URL) {
            guard let data = try? Data(contentsOf: file),
                  let saved = try? JSONDecoder().decode(Snapshot.self, from: data),
                  saved.version == Self.currentVersion else { return nil }
            self = saved
        }

        /// Every call once, though a resumed session's log repeats the calls of the one before it.
        var records: [TokenRecord] {
            var ids: Set<String> = []
            return logs.sorted { $0.key < $1.key }
                .flatMap(\.value.records)
                .filter { ids.insert($0.id).inserted }
        }
    }

    private actor Scanner {
        /// Working agents change their logs constantly, and the file only has to spare the next launch most of the reading.
        static let saveInterval: Duration = .seconds(300)
        let claude: URL
        let codex: URL
        let file: URL
        private var snapshot: Snapshot
        private var isUnsaved = false
        private var lastSave: ContinuousClock.Instant?

        init(claude: URL, codex: URL, file: URL, snapshot: Snapshot) {
            self.claude = claude
            self.codex = codex
            self.file = file
            self.snapshot = snapshot
        }

        func scan() async -> [TokenRecord] {
            let found = Self.logs(under: claude, of: .claude) + Self.logs(under: codex, of: .codex)
            let changed = found.filter { snapshot.logs[$0.url.path]?.stamp != $0.stamp }
            let paths = Set(found.map(\.url.path))
            let kept = snapshot.logs.filter { paths.contains($0.key) }
            if !changed.isEmpty || kept.count != snapshot.logs.count { isUnsaved = true }
            snapshot.logs = kept
            await withTaskGroup(of: (String, Log)?.self) { group in
                for (url, harness, stamp) in changed {
                    group.addTask {
                        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
                        let records = harness == .claude ? TokenLogs.claudeRecords(data)
                                                         : TokenLogs.codexRecords(data, file: url.path)
                        return (url.path, Log(stamp: stamp, harness: harness, records: records))
                    }
                }
                for await case let (path, log)? in group { snapshot.logs[path] = log }
            }
            save()
            return snapshot.records
        }

        private func save() {
            guard isUnsaved, lastSave.map({ .now - $0 >= Self.saveInterval }) ?? true else { return }
            guard (try? JSONEncoder().encode(snapshot).write(to: file, options: .atomic)) != nil else { return }
            isUnsaved = false
            lastSave = .now
        }

        private static func logs(under root: URL, of harness: HarnessKind) -> [(url: URL, harness: HarnessKind, stamp: Stamp)] {
            let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
            var found: [(url: URL, harness: HarnessKind, stamp: Stamp)] = []
            for case let url as URL in walker where url.pathExtension == "jsonl" {
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                found.append((url, harness, Stamp(size: values.fileSize ?? 0, modified: values.contentModificationDate ?? .distantPast)))
            }
            return found
        }
    }
}
