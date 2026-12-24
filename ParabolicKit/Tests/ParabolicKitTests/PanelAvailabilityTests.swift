import Foundation
import Testing
@testable import ParabolicKit

@MainActor @Suite struct PanelAvailabilityTests {
    private func makeStore() throws -> (AgentStore, URL) {
        let root = try temporaryRoot()
        let folder = root.appending(path: "project", directoryHint: .isDirectory)
        return (AgentStore(root: root, makeHarness: FakeHarnesses().make), folder)
    }

    private func reasons(_ store: AgentStore) -> [PanelAction: String] {
        Dictionary(uniqueKeysWithValues: PanelAction.allCases.compactMap { action in
            store.availability(of: action).reason.map { (action, $0) }
        })
    }

    @Test func anEmptyChatHasNoAgentToolsAndNoProject() throws {
        let (store, _) = try makeStore()
        defer { store.shutdown() }
        store.arrange { $0.set(.newChat(folder: nil), in: $0.focusedID) }
        #expect(Set(reasons(store).keys) == Set(PanelAction.allCases))
    }

    @Test func anEmptyChatWithAFolderStillHasNoBrowser() throws {
        let (store, folder) = try makeStore()
        defer { store.shutdown() }
        store.arrange { $0.set(.newChat(folder: folder), in: $0.focusedID) }
        #expect(store.availability(of: .changes).isAvailable)
        #expect(store.availability(of: .showInFinder).isAvailable)
        #expect(Set(reasons(store).keys) == [.browser, .terminal, .rawOutput, .sendOutput, .startWhenFinished, .rename, .fork])
    }

    @Test func aWorkingAgentCantBeForkedButEverythingElseWorks() throws {
        let (store, folder) = try makeStore()
        defer { store.shutdown() }
        let a = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        _ = store.createAgent(harness: .codex, model: "gpt", folder: folder)
        store.arrange { $0.show(a.id) }
        #expect(reasons(store).isEmpty)
        a.ingest(.status(.working))
        #expect(Set(reasons(store).keys) == [.fork])
        a.ingest(.status(.idle))
        #expect(store.availability(of: .fork).isAvailable)
    }

    @Test func aLoneAgentCantSendOutputAnywhere() throws {
        let (store, folder) = try makeStore()
        defer { store.shutdown() }
        let a = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        store.arrange { $0.show(a.id) }
        #expect(Set(reasons(store).keys) == [.sendOutput])
        #expect(store.availability(of: .sendOutput).reason?.contains("another agent") == true)
    }

    @Test func severalAgentsOfferEverything() throws {
        let (store, folder) = try makeStore()
        defer { store.shutdown() }
        let a = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        _ = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        store.arrange { $0.show(a.id) }
        #expect(reasons(store).isEmpty)
        #expect(store.offers(.changes) && store.offers(.browser))
    }
}
