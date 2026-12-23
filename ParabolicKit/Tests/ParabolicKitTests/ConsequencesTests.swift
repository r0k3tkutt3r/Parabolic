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

    @Test func forwardingSaysWhenTheReceiverAsksLessOrAStartGivesWay() throws {
        let (store, a) = try agents(["p", "p"])
        a[1].setPermissionMode(.auto)
        store.setStart(StartDraft(source: a[0].id, target: .agent(a[1].id), prompt: "Review", includesFinalMessage: true))
        let message = try #require(store.forwardingConfirmation(from: a[0].id, to: a[1].id)).message
        #expect(message.contains("asks you about less: Claude 2 is in “Auto mode”, and Claude 1 in “Ask first”."))
        #expect(message.contains("This replaces the start already set for Claude 2."))
    }

    @Test func aStartWarnsLikeForwardingAndSaysWhatItReplaces() throws {
        let (store, a) = try agents(["acme/api", "other/api"])
        a[1].setPermissionMode(.acceptEdits)
        store.chain(a[0].id, to: a[1].id)
        let draft = StartDraft(source: a[0].id, target: .agent(a[1].id), prompt: "Review", includesFinalMessage: true)
        #expect(store.notes(on: draft)?.warnings == [
            "This replaces Send Output To: Claude 1’s turns stop going to Claude 2.",
            "This crosses projects: what Claude 1 writes in acme/api goes to an agent working in other/api.",
            "This reaches an agent that asks you about less: Claude 2 is in “Accept edits”, and Claude 1 in “Ask first”.",
        ])
        store.setStart(draft)
        #expect(store.notes(on: draft)?.warnings.first == "This replaces the start already set for Claude 2.")
        let edit = StartDraft(source: a[0].id, target: .agent(a[1].id), prompt: "Review", includesFinalMessage: false, editing: store.chains[0])
        #expect(store.notes(on: edit)?.warnings.count == 2, "an edit replaces nothing else")
        store.unchain(a[0].id, from: a[1].id)
        #expect(store.notes(on: edit)?.warnings.first?.contains("already run") == true)
    }

    @Test func aStartOnANewAgentWarnsBeforeThereIsOne() throws {
        let (store, a) = try agents(["acme/api"])
        let elsewhere = store.root.appending(path: "other/api")
        func warnings(_ folder: URL, _ mode: PermissionMode) -> [String]? {
            store.notes(on: StartDraft(source: a[0].id, target: .new(.codex, model: "gpt", folder: folder, mode: mode),
                                       prompt: "Review", includesFinalMessage: false))?.warnings
        }
        #expect(warnings(a[0].folder, .default) == [])
        #expect(warnings(elsewhere, .auto) == [
            "This crosses projects: Claude 1 works in acme/api, and the new agent in other/api.",
            "This reaches an agent that asks you about less: the new agent is in “Approve for me”, and Claude 1 in “Ask first”.",
        ])
        #expect(store.sessions.count == 1)
    }

    @Test func removalNamesTheStartsItCancels() throws {
        let (store, a) = try agents(["p", "p", "p"])
        store.setStart(StartDraft(source: a[0].id, target: .agent(a[1].id), prompt: "Review", includesFinalMessage: true))
        store.setStart(StartDraft(source: a[2].id, target: .agent(a[0].id), prompt: "Plan", includesFinalMessage: true))
        #expect(store.removalWarning(for: a[0].id) == "Its conversation history is deleted. It no longer starts Claude 2 when it finishes. "
                + "It no longer starts when Claude 3 finishes.")
    }
}
