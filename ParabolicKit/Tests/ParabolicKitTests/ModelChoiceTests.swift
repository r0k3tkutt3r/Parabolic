import Foundation
import Testing
@testable import ParabolicKit

@Suite struct ModelChoiceTests {
    @Test func claudesInitializeListBecomesThePickersModels() throws {
        let line = try #require(Fixture.lines("initialize.jsonl").first)
        let options = try #require(ClaudeModels.parse(line))
        let main = options.filter { !$0.isOverflow }

        #expect(main.map(\.id) == ["opus", "sonnet", "fable", "haiku"], "the default alias is a badge, not a row")
        #expect(main.filter(\.isDefault).map(\.id) == ["opus"], "Default marks what the alias resolves to")
        #expect(main.first?.displayName == "Opus 5.5")
        #expect(main.first?.efforts == ["low", "medium", "high", "xhigh", "max"])
        #expect(main.filter(\.supportsFastMode).map(\.id) == ["opus", "fable"])
        #expect(options.contains { $0.isOverflow && $0.id == "claude-opus-4-6" }, "older models go under More models")
        #expect(ClaudeModels.parse(#"{"type":"system","subtype":"init"}"#) == nil)
    }

    @Test func claudesInitializeCommandsBecomeSkillSuggestions() throws {
        let line = try #require(Fixture.lines("initialize.jsonl").first)
        let options = try #require(SkillCatalog.claudeOptions(line))
        #expect(options.map(\.name) == ["analog-found-footage-horror", "animation", "anime-style"])
        #expect(options.first { $0.name == "animation" }?.summary.contains("Blender") == true)
        #expect(SkillCatalog.claudeOptions(#"{"type":"system","subtype":"init"}"#) == nil)
    }

    @Test func arrowKeysStepTheEffortAndStopAtTheEnds() {
        let opus = ModelOption(id: "opus", displayName: "Opus", efforts: ["low", "medium", "high", "xhigh", "max"],
                               defaultEffort: "high")
        #expect(opus.effort(steppingFrom: "medium", by: 1) == "high")
        #expect(opus.effort(steppingFrom: "medium", by: -1) == "low")
        #expect(opus.effort(steppingFrom: "max", by: 1) == "max", "no wrap from the top")
        #expect(opus.effort(steppingFrom: "low", by: -1) == "low", "no wrap from the bottom")
        #expect(opus.effort(steppingFrom: nil, by: 1) == "xhigh", "Default steps from the model's own level")
        #expect(opus.effort(steppingFrom: nil, by: -1) == "medium")

        let claude = ModelOption(id: "opus", displayName: "Opus", efforts: ["low", "medium", "high"])
        #expect(claude.effort(steppingFrom: nil, by: 1) == "low", "an unnamed default sits below the lowest level")
        #expect(claude.effort(steppingFrom: "low", by: -1) == nil, "so stepping down returns to Default")
        #expect(claude.effort(steppingFrom: nil, by: -1) == nil)
        #expect(ModelOption(id: "x", displayName: "X").effort(steppingFrom: nil, by: 1) == nil, "no levels, no change")
    }

    @Test func effortAndFastModeReachClaudesCommandLine() {
        let folder = URL(filePath: "/tmp")
        let plain = ClaudeHarness.arguments(for: AgentConfig(agentID: AgentID(), folder: folder, model: "opus", resume: nil))
        #expect(!plain.contains("--effort") && !plain.contains("--settings"))

        let tuned = ClaudeHarness.arguments(for: AgentConfig(agentID: AgentID(), folder: folder, model: "opus",
                                                             resume: nil, effort: "high", fastMode: true))
        let effort = try? #require(tuned.firstIndex(of: "--effort"))
        #expect(effort.map { tuned[$0 + 1] } == "high")
        let settings = try? #require(tuned.firstIndex(of: "--settings"))
        #expect(settings.map { tuned[$0 + 1] } == #"{"fastMode":true}"#)
    }

    @Test func fastModeIsReportedOnlyWhenOnOrRefused() {
        #expect(ClaudeEventParser.fastMode(state: "off", reason: "sdk_opt_in_required") == nil)
        #expect(ClaudeEventParser.fastMode(state: "on", reason: nil) == FastModeStatus(isOn: true))
        let refused = ClaudeEventParser.fastMode(state: "off", reason: "extra_usage_disabled")
        #expect(refused?.isOn == false)
        #expect(refused?.unavailableReason?.contains("extra usage") == true)
    }

    @Test func codexTurnsCarryTheEffortOnlyWhenOneIsChosen() throws {
        let input = [InputItem.text("hi")]
        let chosen = String(decoding: try JSONEncoder().encode(TurnStartParams(threadId: "t", input: input, effort: "high")), as: UTF8.self)
        let unset = String(decoding: try JSONEncoder().encode(TurnStartParams(threadId: "t", input: input)), as: UTF8.self)
        #expect(chosen.contains(#""effort":"high""#))
        #expect(!unset.contains("effort"), "the model's own default applies")
    }

    @MainActor @Test func effortSwitchesInPlaceButFastModeResumesTheConversationAnew() async throws {
        let root = try temporaryRoot()
        let fakes = FakeHarnesses()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let agent = store.createAgent(harness: .claude, model: "opus", folder: root.appending(path: "p"))
        agent.send("hello")
        await eventually({ agent.record.sessionID == "sess-1" && agent.status == .idle }, "first turn finishes")

        agent.setEffort("high")
        await eventually({ fakes.all.first?.calls.withLock { $0.actions } == [.setEffort("high")] }, "effort changes in place")
        agent.setFastMode(true)
        agent.send("again")
        await eventually({ fakes.all.count == 2 && agent.status == .idle }, "second turn runs on a new harness")
        let start = try #require(fakes.all.last?.calls.withLock { $0.starts.first })
        #expect(start.effort == "high")
        #expect(start.fastMode)
        #expect(start.resume == SessionRef(id: "sess-1"))
        let reopened = AgentStore(root: root, makeHarness: fakes.make).session(agent.id)?.record
        #expect(reopened?.effort == "high" && reopened?.fastMode == true, "the choices persist")
    }
}
