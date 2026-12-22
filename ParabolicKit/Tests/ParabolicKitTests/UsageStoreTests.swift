import Darwin
import Foundation
import Testing
@testable import ParabolicKit

@MainActor @Suite(.timeLimit(.minutes(1))) struct UsageStoreTests {
    private func window(_ used: Double, resetsAt: Date? = nil) -> RateLimitWindow {
        RateLimitWindow(name: "five_hour", title: "5-hour", utilization: used, resetsAt: resetsAt, isLimited: false)
    }

    @Test func anyAgentsReportBecomesItsHarnesssReadingAndSurvivesRelaunch() async throws {
        let windows = [window(0.5, resetsAt: Date(timeIntervalSince1970: 1_797_565_800))]
        let fakes = FakeHarnesses(FakeBehavior(turn: { text, session in [.rateLimits(windows)] + FakeBehavior.echo(text, session) }))
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        #expect(store.usage.readings.isEmpty)
        store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: "p")).send("hi")
        await eventually({ store.usage.readings[.claude]?.windows == windows }, "the reading is kept")
        #expect(store.usage.readings[.codex] == nil, "one harness's limits say nothing of the other's")

        let relaunched = AgentStore(root: root, makeHarness: FakeHarnesses().make).usage.readings
        #expect(relaunched[.claude]?.windows == windows)
    }

    @Test func aReadingKeepsItsTimeAcrossLaunchesAndTheNewestWins() throws {
        let file = try temporaryRoot().appending(path: "usage.json")
        let store = UsageStore(file: file)
        store.record([window(0.2)], from: .claude, at: Date(timeIntervalSince1970: 100))
        store.record([window(0.3)], from: .claude, at: Date(timeIntervalSince1970: 200))
        store.record([window(0.9)], from: .codex, at: Date(timeIntervalSince1970: 300))
        #expect(UsageStore(file: file).readings == [
            .claude: UsageReading(windows: [window(0.3)], readAt: Date(timeIntervalSince1970: 200)),
            .codex: UsageReading(windows: [window(0.9)], readAt: Date(timeIntervalSince1970: 300)),
        ])
    }

    @Test func aResetWindowSaysItAwaitsAnUpdateRatherThanZero() {
        let reset = Date(timeIntervalSince1970: 10_000)
        let stale = window(0.46, resetsAt: reset)
        #expect(stale.used(at: reset - 3600) == 0.46, "an old reading still holds until the reset")
        #expect(stale.usageText(at: reset - 3600, as: .used) == "46% used")
        #expect(stale.usageText(at: reset - 3600, as: .left) == "54% left")
        #expect(stale.used(at: reset) == nil)
        #expect(stale.usageText(at: reset, as: .left) == "Reset, awaiting update")
        #expect(stale.usageText(at: reset, as: .used) == "Reset, awaiting update")
        #expect(window(0.01, resetsAt: reset + 5 * 3600).usageText(at: reset + 1, as: .used) == "1% used", "a fresh reading")
    }

    @Test func theFoldedSummaryWarnsNearALimit() {
        let now = Date(timeIntervalSince1970: 10_000)
        func summary(_ claude: [RateLimitWindow], _ codex: [RateLimitWindow] = [], tokens: Int = 0) -> UsageSummary {
            var readings: [HarnessKind: UsageReading] = [:]
            if !claude.isEmpty { readings[.claude] = UsageReading(windows: claude, readAt: now) }
            if !codex.isEmpty { readings[.codex] = UsageReading(windows: codex, readAt: now) }
            return UsageSummary(readings: readings, tokensToday: tokens, now: now)
        }
        #expect(summary([]).text == "No usage yet")
        #expect(summary([], tokens: 1200).text == "1.2K tokens today")
        #expect(summary([window(0.2), window(0.46)], [window(0.12)]).text == "Claude 46% · Codex 12%")
        #expect(!summary([window(0.79)]).isWarning)
        #expect(summary([window(0.8)], [window(0.95)]).text == "Codex 5-hour at 95%")
        #expect(summary([window(0.8)]).isWarning)
        #expect(summary([window(0.99, resetsAt: now - 1)]) == summary([window(0, resetsAt: now)]))
        #expect(summary([window(0.99, resetsAt: now - 1)]).text == "Claude reset")

        func left(_ claude: [RateLimitWindow]) -> UsageSummary {
            UsageSummary(readings: [.claude: UsageReading(windows: claude, readAt: now)], tokensToday: 0, showing: .left, now: now)
        }
        #expect(left([window(0.2), window(0.46)]).text == "Claude 54% left")
        #expect(left([window(0.8)]).text == "Claude 5-hour 20% left")
        #expect(left([window(0.8)]).isWarning, "warns by what is used")
        #expect(left([window(1.1)]).text == "Claude 5-hour 0% left")
        #expect(left([window(0.99, resetsAt: now - 1)]).text == "Claude reset")
    }

    @Test func aWindowResetsAtItsTime() {
        let reset = Date(timeIntervalSince1970: 1000)
        #expect(!window(0.5, resetsAt: reset).hasReset(by: reset.addingTimeInterval(-1)))
        #expect(window(0.5, resetsAt: reset).hasReset(by: reset))
        #expect(!window(0.5).hasReset(by: reset), "unknown until the harness says")
    }

    @Test func aWorkingAgentIsAskedForTheLimitsUntilItsTurnEnds() async throws {
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, _ in [.status(.working)] }))
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        store.followUsage(codex: try FakeCodex().server, pollingEvery: .milliseconds(10))
        for name in ["a", "b"] { store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: name)).send("hi") }
        func reads() -> [Int] { fakes.all.map { $0.calls.withLock { $0.limitReads } } }

        await eventually({ (reads().first ?? 0) >= 2 }, "asked again and again mid-turn")
        #expect(reads().last == 0, "the limits are shared, so one agent is enough")
        fakes.all.forEach { $0.finishTurn() }
        await eventually({ store.sessions.allSatisfy { !$0.status.isMidTurn } }, "the turns end")
        try await Task.sleep(for: .milliseconds(30))
        let settled = reads()
        try await Task.sleep(for: .milliseconds(100))
        #expect(reads() == settled, "idle agents spend nothing, so nothing is asked")
    }

    @Test func claudesLimitsAreReadAtLaunchBeforeAnyTurn() async throws {
        let store = AgentStore(root: try temporaryRoot(), makeHarness: FakeHarnesses().make)
        let windows = [window(0.4)]
        store.followUsage(codex: try FakeCodex().server) { windows }
        await eventually({ store.usage.readings[.claude]?.windows == windows }, "read with no agent")
    }

    @Test func aRunningCodexTurnsLimitsAreReadAgain() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        try await harness.send(UserInput(text: "limits"))
        _ = await collect(harness.events, until: isTurnEnd)
        var readings = fake.server.rateLimits.makeAsyncIterator()
        #expect(await readings.next()?.first?.utilization == 0.85)
        await harness.refreshLimits()
        #expect(await readings.next()?.first?.utilization == 0.1)
        await harness.stop()
    }

    @Test func anUpdateRightBehindAReadsAnswerWins() async throws {
        let fake = try FakeCodex()
        let (harness, _) = try await fake.harness()
        try await harness.send(UserInput(text: "overtake"))
        _ = await collect(harness.events, until: isTurnEnd)
        let usage = UsageStore(file: try temporaryRoot().appending(path: "usage.json"))
        let following = Task { for await windows in fake.server.rateLimits { usage.record(windows, from: .codex) } }
        for _ in 0..<20 { await harness.refreshLimits() }
        // Answered after all of those.
        _ = try await fake.server.models()
        await eventually({ usage.readings[.codex]?.windows.first?.utilization == 0.85 }, "the update is the last word")
        try await Task.sleep(for: .milliseconds(50))
        #expect(usage.readings[.codex]?.windows.first?.utilization == 0.85)
        following.cancel()
        await harness.stop()
    }

    @Test func anotherCodexPlansWindowsReplaceTheOldOnes() async throws {
        let fake = try FakeCodex()
        let store = AgentStore(root: try temporaryRoot(), makeHarness: FakeHarnesses().make)
        func titles() -> [String]? { store.usage.readings[.codex]?.windows.map(\.title) }
        store.followUsage(codex: fake.server)
        await eventuallyLong({ titles() == ["5-hour", "Weekly"] }, "the first plan's")
        let (harness, _) = try await fake.harness()
        try await harness.send(UserInput(text: "plan"))
        await eventuallyLong({ titles() == ["Monthly"] }, "the weekly window is gone, not kept")
        await harness.stop()
    }

    @Test func codexLimitsAreReadAtLaunchThenFollowed() async throws {
        let fake = try FakeCodex()
        let root = try temporaryRoot()
        let server = fake.server
        let store = AgentStore(root: root, makeHarness: { _ in CodexHarness(server: server) })
        func used() -> [Double]? { store.usage.readings[.codex]?.windows.map(\.utilization) }

        store.followUsage(codex: server)
        await eventuallyLong({ used() == [0.1, 0.2] }, "read with no agent running")
        let agent = store.createAgent(harness: .codex, model: "big", folder: root.appending(path: "p"))
        agent.send("limits")
        await eventuallyLong({ used() == [0.85, 0.2] }, "a turn's sparse update moves only its own window")
        #expect(fake.launches == 1)

        agent.send("die")
        await eventuallyLong({ agent.status == .error }, "the server is gone")
        let (next, _) = try await fake.harness()
        await eventuallyLong({ used() == [0.1, 0.2] }, "a fresh server's limits are read too")
        await next.stop()
        if let pid = await server.pid { kill(pid, SIGKILL) }
    }
}

/// Fixtures/codex/rate-limits.jsonl: a read, then a turn whose update follows it.
@Suite struct CodexRateLimitsTests {
    private func capture() throws -> (read: CodexRateLimits.ReadResult, update: CodexRateLimits.Update) {
        let lines = try CodexFixture.lines("rate-limits.jsonl")
        let read = try #require(lines.first { $0.method == nil && $0.raw.contains("rateLimitsByLimitId") })
        let update = try #require(lines.last { $0.method == "account/rateLimits/updated" })
        return (try #require(try JSONDecoder().decode(RPCResponse<CodexRateLimits.ReadResult>.self, from: read.data).result),
                try #require(update.params(CodexRateLimits.Update.self)))
    }

    private func decode<T: Decodable>(_ json: String, as: T.Type) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }

    @Test func aReadListsEveryWindowAndAnUpdateMovesThem() throws {
        let (read, update) = try capture()
        var limits = CodexRateLimits(read)
        func windows(_ resets: (Double, Double)) -> [RateLimitWindow] {
            [RateLimitWindow(name: "codex/primary", title: "5-hour", utilization: 0,
                             resetsAt: Date(timeIntervalSince1970: resets.0), isLimited: false),
             RateLimitWindow(name: "codex/secondary", title: "Weekly", utilization: 0.11,
                             resetsAt: Date(timeIntervalSince1970: resets.1), isLimited: false)]
        }
        #expect(limits.windows == windows((1_797_655_590, 1_798_155_373)))
        limits.merge(update)
        #expect(limits.windows == windows((1_797_655_593, 1_798_155_374)))
    }

    @Test func aFreePlansOneWindowIsMonthly() throws {
        let line = try #require(CodexFixture.lines("plain.jsonl").last { $0.method == "account/rateLimits/updated" })
        var limits = CodexRateLimits()
        limits.merge(try #require(line.params(CodexRateLimits.Update.self)))
        #expect(limits.windows.map(\.title) == ["Monthly"])
    }

    @Test func otherLimitsFollowTheMainOneUnderTheirOwnNames() throws {
        let read = try decode("""
            {"rateLimits": {"limitId": "codex"}, "rateLimitsByLimitId": {
              "a_model": {"limitId": "a_model", "limitName": "Spark", "primary": {"usedPercent": 100, "windowDurationMins": 10080}},
              "codex": {"limitId": "codex", "primary": {"usedPercent": 5, "windowDurationMins": 300}}}}
            """, as: CodexRateLimits.ReadResult.self)
        var limits = CodexRateLimits(read)
        #expect(limits.windows.map(\.title) == ["5-hour", "Weekly Spark"])
        #expect(limits.windows.map(\.isLimited) == [false, true])
        limits.merge(try decode(#"{"rateLimits": {"limitId": "a_model", "primary": {"usedPercent": 1, "windowDurationMins": 10080}}}"#,
                                as: CodexRateLimits.Update.self))
        #expect(limits.windows.map(\.title) == ["5-hour", "Weekly Spark"], "an update without the name keeps it")
        #expect(limits.windows.map(\.utilization) == [0.05, 0.01])
    }
}
