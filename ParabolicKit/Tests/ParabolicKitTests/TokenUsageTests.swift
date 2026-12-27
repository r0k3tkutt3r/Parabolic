import Foundation
import Testing
@testable import ParabolicKit

@MainActor @Suite struct TokenUsageTests {
    private static func claudeLine(_ id: String, _ time: String, input: Int, output: Int) -> String {
        #"{"type":"assistant","timestamp":"\#(time)","message":{"id":"\#(id)","content":[],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":10,"cache_read_input_tokens":100,"output_tokens":\#(output)}}}"#
    }

    private static func codexLine(_ time: String, total: Int?) -> String {
        let info = total.map { #"{"total_token_usage":{"total_tokens":\#($0)}}"# } ?? "null"
        return #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":\#(info)}}"#
    }

    private func write(_ lines: [String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func eachCallCountsOnceAcrossBothHarnessesAndWindows() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "tokens-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let claude = root.appending(path: "claude"), codex = root.appending(path: "codex")

        // msg_a is logged once per content block and again in a resumed session's copy.
        try write([Self.claudeLine("msg_a", "2026-12-13T10:00:00.000Z", input: 2, output: 8),
                   Self.claudeLine("msg_a", "2026-12-13T10:00:00.500Z", input: 2, output: 8),
                   #"{"type":"user","message":{"content":"the word usage in a prompt"}}"#,
                   Self.claudeLine("msg_b", "2026-12-01T10:00:00.000Z", input: 5, output: 5)],
                  to: claude.appending(path: "proj/one.jsonl"))
        try write([Self.claudeLine("msg_a", "2026-12-13T10:00:00.000Z", input: 2, output: 8)],
                  to: claude.appending(path: "proj/sub/two.jsonl"))
        // Running totals: 100, repeated, then 250. A null info carries nothing.
        try write([Self.codexLine("2026-12-13T09:00:00.000Z", total: 100),
                   Self.codexLine("2026-12-13T09:00:01.000Z", total: 100),
                   Self.codexLine("2026-12-13T09:00:02.000Z", total: nil),
                   Self.codexLine("2026-11-01T09:00:03.000Z", total: 250)],
                  to: codex.appending(path: "2026/12/13/rollout.jsonl"))

        let usage = TokenUsage(claude: claude, codex: codex, file: root.appending(path: "tokens.json"))
        await usage.refresh()
        let now = try Date("2026-12-13T20:00:00Z", strategy: .iso8601)

        #expect(usage.totals(in: .all, now: now) == [.claude: 120 + 120, .codex: 250])
        let calendar = Calendar.current
        #expect(TokenWindow.today.start(now: now) == calendar.startOfDay(for: now))
        let today = usage.totals(in: .today, now: now)
        #expect(today[.claude] == 120 && today[.codex] == 100, "older calls fall outside today")
        #expect(usage.totals(in: .month, now: now) == [.claude: 240, .codex: 100])

        try write([Self.claudeLine("msg_c", "2026-12-13T11:00:00.000Z", input: 1, output: 1)],
                  to: claude.appending(path: "proj/three.jsonl"))
        await usage.refresh()
        #expect(usage.totals(in: .all, now: now)[.claude] == 240 + 112, "a refresh picks up new logs")
    }

    @Test func aRelaunchShowsTheLastCountBeforeReadingAnyLog() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "tokens-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let claude = root.appending(path: "claude"), codex = root.appending(path: "codex")
        let file = root.appending(path: "tokens.json")
        let first = Self.claudeLine("msg_a", "2026-12-13T10:00:00.000Z", input: 2, output: 8)
        let grown = claude.appending(path: "grown.jsonl"), deleted = claude.appending(path: "deleted.jsonl")
        try write([first], to: grown)
        try write([Self.claudeLine("msg_b", "2026-12-13T10:00:00.000Z", input: 5, output: 5)], to: deleted)
        try write([Self.codexLine("2026-12-13T09:00:00.000Z", total: 100)], to: codex.appending(path: "rollout.jsonl"))

        let before = TokenUsage(claude: claude, codex: codex, file: file)
        #expect(!before.hasLoaded, "with nothing saved there is no count to show yet")
        await before.refresh()

        // While the app is closed, one log grows, one goes away and one appears.
        try write([first, Self.claudeLine("msg_c", "2026-12-13T11:00:00.000Z", input: 1, output: 1)], to: grown)
        try FileManager.default.removeItem(at: deleted)
        try write([Self.codexLine("2026-12-13T12:00:00.000Z", total: 7)], to: codex.appending(path: "new.jsonl"))

        let after = TokenUsage(claude: claude, codex: codex, file: file)
        #expect(after.hasLoaded)
        #expect(after.totals(in: .all) == [.claude: 120 + 120, .codex: 100], "the last count, as it was saved")
        await after.refresh()
        #expect(after.totals(in: .all) == [.claude: 120 + 112, .codex: 107], "then what changed since")
    }

    @Test(arguments: ["not json", #"{"version":0,"logs":{}}"#])
    func aSavedCountThatCannotBeUsedIsCountedAgain(saved: String) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "tokens-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let claude = root.appending(path: "claude"), file = root.appending(path: "tokens.json")
        try write([Self.claudeLine("msg_a", "2026-12-13T10:00:00.000Z", input: 2, output: 8)], to: claude.appending(path: "one.jsonl"))
        try write([saved], to: file)

        let usage = TokenUsage(claude: claude, codex: root.appending(path: "codex"), file: file)
        #expect(!usage.hasLoaded, "zero would read as a real count")
        await usage.refresh()
        #expect(usage.totals(in: .all) == [.claude: 120])
        #expect(TokenUsage(claude: claude, codex: root, file: file).hasLoaded, "the bad file was replaced")
    }

    @Test func everyMatchingLineIsReadWhereverItSitsInTheFile() {
        let a = Self.claudeLine("a", "2026-12-13T10:00:00.000Z", input: 1, output: 1)
        let b = Self.claudeLine("b", "2026-12-13T10:00:00.000Z", input: 1, output: 1)
        let ids = { (text: String) in TokenLogs.claudeRecords(Data(text.utf8)).map(\.id) }
        #expect(ids(a + "\n" + b) == ["a", "b"], "the last line may have no line break yet")
        #expect(ids("\n\n{}\n" + a + "\n\n{}\n" + b + "\n{}\n") == ["a", "b"])
        #expect(ids(a + "\n" + String(b.dropLast(9))) == ["a"], "a line still being written waits for its end")
        #expect(ids("") == [])
    }
}
