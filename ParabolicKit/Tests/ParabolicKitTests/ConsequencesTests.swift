import Foundation
import Testing
@testable import ParabolicKit

@MainActor @Suite(.timeLimit(.minutes(1))) struct ConsequencesTests {
    private func agents(_ folders: [String], _ fakes: FakeHarnesses = FakeHarnesses()) throws -> (AgentStore, [AgentSession]) {
        let root = try temporaryRoot()
        let store = AgentStore(root: root, makeHarness: fakes.make)
        let made = folders.map { store.createAgent(harness: .claude, model: "haiku", folder: root.appending(path: $0)) }
        return (store, made)
    }

    @Test func forwardingNamesBothEndsAndHowToStop() throws {
        let (store, a) = try agents(["p", "p"])
        let confirmation = try #require(store.forwardingConfirmation(from: a[0].id, to: a[1].id))
        #expect(confirmation.title == "Send Claude 1’s output to Claude 2?")
        #expect(confirmation.message.hasPrefix("Claude 1 (p) → Claude 2 (p)\n\n"))
        #expect(confirmation.message.contains("Every turn Claude 1 finishes from now on is sent to Claude 2."))
        #expect(confirmation.message.contains("To stop,"))
        #expect(!confirmation.message.contains("crosses projects"))
        #expect(store.chains.isEmpty, "asking turns nothing on")
    }

    @Test func closingALoopSaysItRunsUntilStopped() throws {
        let (store, a) = try agents(["p", "p"])
        #expect(store.forwardingConfirmation(from: a[1].id, to: a[0].id)?.message.contains("loop") == false)
        store.chain(a[0].id, to: a[1].id)
        #expect(store.forwardingConfirmation(from: a[1].id, to: a[0].id)?.message.contains("until you choose Stop Loop") == true)
    }

    @Test func crossingProjectsWithTheSameFolderNameSaysWhichIsWhich() throws {
        let (store, a) = try agents(["acme/api", "other/api"])
        let message = try #require(store.forwardingConfirmation(from: a[0].id, to: a[1].id)).message
        #expect(message.hasPrefix("Claude 1 (acme/api) → Claude 2 (other/api)"))
        #expect(message.contains("This crosses projects: what Claude 1 writes in acme/api goes to an agent working in other/api."))
    }

    @Test func removingAnIdleUnlinkedAgentOnlyDeletesItsHistory() throws {
        let (store, a) = try agents(["p"])
        #expect(store.removalWarning(for: a[0].id) == "Its conversation history is deleted.")
    }

    @Test func removalNamesRunningWorkAndEveryLink() async throws {
        let fakes = FakeHarnesses(FakeBehavior(turn: { _, _ in [.status(.working)] }))
        let (store, a) = try agents(["p", "p", "p"], fakes)
        store.chain(a[0].id, to: a[1].id)
        store.chain(a[2].id, to: a[0].id)
        a[0].send("go")
        #expect(store.removalWarning(for: a[0].id) == "Its conversation history is deleted. Its unfinished work is stopped. "
                + "It stops sending its output to Claude 2. Claude 3 stops sending output to it.")
    }
}
