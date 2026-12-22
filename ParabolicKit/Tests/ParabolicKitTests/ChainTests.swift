import Foundation
import Testing
@testable import ParabolicKit

@MainActor @Suite(.timeLimit(.minutes(1))) struct ChainTests {
    private func makeStore(_ fakes: FakeHarnesses = FakeHarnesses()) throws -> (store: AgentStore, folder: URL) {
        let root = try temporaryRoot()
        return (AgentStore(root: root, makeHarness: fakes.make), root.appending(path: "project"))
    }

    private func texts(_ session: AgentSession) -> [String] {
        session.transcript.items.compactMap { if case .user(_, let text, _) = $0 { text } else { nil } }
    }

    private func notices(_ session: AgentSession) -> [String] {
        session.transcript.items.compactMap { if case .notice(_, let text) = $0 { text } else { nil } }
    }

    private func finishedTurns(_ session: AgentSession) -> Int {
        session.transcript.items.count { if case .turnEnd = $0 { true } else { false } }
    }

    @Test func everyFinishedTurnGoesToTheTarget() async throws {
        let (store, folder) = try makeStore()
        let a = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let b = store.createAgent(harness: .codex, model: "gpt", folder: folder)
        store.chain(a.id, to: b.id)
        a.send("one")
        await eventually({ finishedTurns(b) == 1 && a.status == .idle }, "the first turn is passed on")
        a.send("two")
        await eventually({ finishedTurns(b) == 2 }, "so is the second")
        #expect(texts(b) == ["Output from Claude 1:\n\necho one", "Output from Claude 1:\n\necho two"])
        #expect(texts(a) == ["one", "two"])

        store.unchain(a.id, from: b.id)
        await eventually({ a.status == .idle }, "the source is free")
        a.send("three")
        await eventually({ finishedTurns(a) == 3 && a.status == .idle }, "the third turn ends")
        #expect(texts(b).count == 2)
    }

    @Test func aCircleHaltsAtTheUsersLimitUntilTheNextMessage() async throws {
        let (store, folder) = try makeStore()
        store.passLimit = { 5 }
        let a = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let b = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        store.chain(a.id, to: b.id)
        store.chain(b.id, to: a.id)
        a.send("go")
        await eventually({ !notices(b).isEmpty }, "the circle halts")
        #expect(notices(b) == ["Not sent on to Claude 1: agents have passed this on 5 times, the limit in Settings > Agents. "
                               + "Your next message starts the count again."])
        #expect(finishedTurns(a) + finishedTurns(b) == 6)

        await eventually({ a.status == .idle && b.status == .idle }, "both agents rest")
        a.send("again")
        await eventually({ notices(b).count == 2 }, "a new message runs the circle again")
        #expect(finishedTurns(a) + finishedTurns(b) == 12)
    }

    @Test func aCircleRunsUntilTheUserStopsIt() async throws {
        let fakes = FakeHarnesses(FakeBehavior(turn: { text, session in
            text.contains("wait here") ? [.status(.working)] : FakeBehavior.echo(text, session)
        }))
        let (store, folder) = try makeStore(fakes)
        let a = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let b = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let c = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        store.chain(a.id, to: b.id)
        store.chain(b.id, to: a.id)
        store.chain(b.id, to: c.id)
        a.send("go")
        await eventually({ (store.loop(through: store.chains[0])?.passes ?? 0) >= 12 }, "it goes on, counting")
        let loop = try #require(store.loop(through: store.chains[1]))
        #expect(loop.agents == [a.id, b.id])
        #expect(store.loop(through: store.chains[2]) == nil, "the way out of a circle isn't in it")
        store.stop(loop)
        #expect(store.chains == [Chain(source: b.id, target: c.id)])
        await eventually({ a.status == .idle && b.status == .idle && c.status == .idle }, "all rest")
        let turns = finishedTurns(a) + finishedTurns(b)
        try await Task.sleep(for: .milliseconds(50))
        #expect(finishedTurns(a) + finishedTurns(b) == turns)
    }

    @Test func stoppingALoopSparesTheUsersOwnTurns() async throws {
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, _ in [.status(.working)] }))
        let (store, folder) = try makeStore(fakes)
        let a = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let b = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let other = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        store.chain(a.id, to: b.id)
        store.chain(b.id, to: a.id)
        a.send("mine")
        a.deliver(AgentMessage(text: "from the loop", hops: 3, sender: b.id))
        a.deliver(AgentMessage(text: "from outside", hops: 1, sender: other.id))
        b.deliver(AgentMessage(text: "looped", hops: 2, sender: a.id))
        b.send("steered")
        #expect(b.hops == 0, "the user's word starts the count again")
        store.stop(try #require(store.loop(through: store.chains[0])))
        await eventually({ fakes.all.last?.calls.withLock { $0.interrupts } == 1 }, "the loop's turn is stopped, steered or not")
        #expect(fakes.all.first?.calls.withLock { $0.interrupts } == 0)
        #expect(a.record.inbox?.map(\.text) == ["from outside"])
    }

    @Test func aLoopClosedByMessagesCountsAndCanBeStopped() async throws {
        let (store, folder) = try makeStore()
        let a = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let b = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        store.chain(a.id, to: b.id)
        a.send("go")
        await eventually({ finishedTurns(b) == 1 && b.status == .idle }, "one way")
        #expect(store.loop(through: store.chains[0]) == nil)
        _ = try await store.perform(.sendMessage(to: "Claude 1", text: "redo it"), for: b.id)
        await eventually({ finishedTurns(b) == 2 && b.status == .idle }, "and back around")
        #expect(store.loop(through: store.chains[0]) == ChainLoop(agents: [a.id, b.id], passes: 3))
    }

    @Test func aMessageCountsAsAPassAndHaltsAtTheLimit() async throws {
        let (store, folder) = try makeStore()
        store.passLimit = { 5 }
        let a = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let b = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        a.deliver(AgentMessage(text: "late in a chain", hops: 4))
        await eventually({ finishedTurns(a) == 1 && a.status == .idle }, "the source's turn ends")
        _ = try await store.perform(.sendMessage(to: "Claude 2", text: "over to you"), for: a.id)
        await eventually({ finishedTurns(b) == 1 && b.status == .idle }, "the last pass allowed")
        await #expect(throws: BridgeError.self) { try await store.perform(.sendMessage(to: "Claude 1", text: "back"), for: b.id) }
        #expect(notices(b).count == 1)
        #expect(finishedTurns(a) == 1)
    }

    @Test func anOutputWaitsForABusyTargetAndSurvivesAQuit() async throws {
        let fakes = FakeHarnesses(FakeBehavior(turn: { text, session in
            text == "long" ? [.status(.working)] : FakeBehavior.echo(text, session)
        }))
        let (store, folder) = try makeStore(fakes)
        let a = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let b = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        store.chain(a.id, to: b.id)
        b.send("long")
        a.send("one")
        await eventually({ b.record.inbox != nil }, "the output waits")
        #expect(texts(b) == ["long"])
        store.shutdown()

        let relaunched = AgentStore(root: store.root, makeHarness: fakes.make)
        #expect(relaunched.chains == store.chains)
        let restored = try #require(relaunched.session(b.id))
        #expect(restored.record.inbox == [AgentMessage(text: "Output from Claude 1:\n\necho one", hops: 1, sender: a.id)])
        relaunched.releaseInboxes()
        await eventually({ finishedTurns(restored) == 1 }, "it arrives without a bridge")
    }

    @Test func theUserJoiningATurnStartsTheCountAgain() async throws {
        let fakes = FakeHarnesses(FakeBehavior(turn: { text, session in
            text == "long" ? [.status(.working)] : FakeBehavior.echo(text, session)
        }))
        let (store, folder) = try makeStore(fakes)
        store.passLimit = { 5 }
        let a = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let b = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        store.chain(a.id, to: b.id)
        a.deliver(AgentMessage(text: "long", hops: 5))
        a.send("steer")
        await eventually({ finishedTurns(b) == 1 && a.status == .idle }, "a steered turn is passed on")

        a.startTurn(showing: "/compact", canSteer: false) { try await $0.perform(.compact) }
        a.send("typed while it ran")
        a.deliver(AgentMessage(text: "chained", hops: 5))
        fakes.all[0].finishTurn()
        await eventually({ finishedTurns(b) == 2 }, "a turn that mixes both is passed on")
        #expect(notices(a).isEmpty)
    }

    @Test func aChainWithoutATemplateGetsTheDefault() throws {
        let chain = Chain(source: AgentID(), target: AgentID())
        let ids = [chain.source, chain.target].map { "{\"raw\":\"\($0.raw.uuidString)\"}" }
        let saved = Data("{\"source\":\(ids[0]),\"target\":\(ids[1])}".utf8)
        #expect(try JSONDecoder().decode(Chain.self, from: saved) == chain)
    }

    @Test func aFileAHandEditBrokeIsKept() throws {
        let root = try temporaryRoot()
        let broken = Data("{ \"agents\": [ oops".utf8)
        try broken.write(to: root.appending(path: "workspaces.json"))
        let store = AgentStore(root: root, makeHarness: FakeHarnesses().make)
        store.addWorkspace(folder: root)
        #expect(try Data(contentsOf: root.appending(path: "workspaces.unreadable.json")) == broken)
    }

    @Test func removingAnAgentRemovesItsChains() throws {
        let (store, folder) = try makeStore()
        let agents = (0..<3).map { _ in store.createAgent(harness: .claude, model: "haiku", folder: folder).id }
        store.chain(agents[0], to: agents[1])
        store.chain(agents[1], to: agents[2])
        store.chain(agents[2], to: agents[0])
        store.removeAgent(agents[0])
        #expect(store.chains == [Chain(source: agents[1], target: agents[2])])
        #expect(AgentStore(root: store.root).chains == store.chains)
    }

    @Test func anAgentChainsToAnotherOnceAndNeverToItself() {
        var router = ChainRouter()
        let a = AgentID(), b = AgentID()
        router.connect(a, to: a)
        router.connect(a, to: b)
        router.connect(a, to: b)
        #expect(router.chains == [Chain(source: a, target: b)])
    }

    @Test(arguments: [TurnSummary(finalText: "half", interrupted: true), TurnSummary(finalText: " \n")])
    func aTurnWithNothingToSaySendsNothing(_ turn: TurnSummary) {
        let a = AgentID(), b = AgentID()
        #expect(ChainRouter([Chain(source: a, target: b)]).routes(for: turn, of: a, named: "A", hops: 0).isEmpty)
    }

    @Test func aTemplateFillsInItsOwnPlaceholdersOnly() {
        let chain = Chain(source: AgentID(), target: AgentID(), template: "Review {source}'s {thing}: {final_text}")
        #expect(chain.render(source: "Claude 1", finalText: "I set {source} and {final_text}")
                == "Review Claude 1's {thing}: I set {source} and {final_text}")
    }

    @Test func anInboxSavedBeforeChainsStillLoads() throws {
        let saved = Data(#"["[from Claude 1]: hi"]"#.utf8)
        #expect(try JSONDecoder().decode([AgentMessage].self, from: saved) == [AgentMessage(text: "[from Claude 1]: hi", hops: 0)])
    }
}
