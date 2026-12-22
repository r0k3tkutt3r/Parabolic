import Foundation
import IOKit.pwr_mgt
import Observation
import Testing
@testable import ParabolicKit

/// Reads the assertions macOS lists for this process, as `pmset -g assertions` does.
@MainActor @Suite struct KeepAwakeTests {
    @Observable final class Switch {
        var isOn: Bool
        init(_ isOn: Bool = true) { self.isOn = isOn }
    }

    /// Tests share one process, so each looks for its own reason.
    private let reason = "KeepAwakeTests \(UUID().uuidString)"

    private func assertionTypes() -> [String] {
        var all: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess,
              let byProcess = all?.takeRetainedValue() as? [Int: [[String: Any]]] else { return [] }
        return (byProcess[Int(getpid())] ?? [])
            .filter { $0[kIOPMAssertionNameKey] as? String == reason }
            .compactMap { $0[kIOPMAssertionTypeKey] as? String }
    }

    private func store(turn: @escaping @Sendable (String) -> [AgentEvent]) throws -> AgentStore {
        AgentStore(root: try temporaryRoot(), makeHarness: FakeHarnesses(FakeBehavior { text, _ in turn(text) }).make)
    }

    private nonisolated static func startsThenEnds(_ text: String) -> [AgentEvent] {
        text == "end" ? [.turnCompleted(TurnSummary(finalText: "")), .status(.idle)] : [.status(.working)]
    }

    @Test func heldFromTheFirstAgentWorkingUntilTheLastStops() async throws {
        let store = try store(turn: Self.startsThenEnds)
        let folder = URL.temporaryDirectory
        let first = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let second = store.createAgent(harness: .claude, model: "haiku", folder: folder)
        let keepAwake = KeepAwake(reason: reason) { store.hasWorkingAgent }
        #expect(!keepAwake.isHeld)
        #expect(assertionTypes().isEmpty)

        first.send("start")
        await eventually({ keepAwake.isHeld }, "an agent works")
        // Idle system sleep only: the display may still sleep.
        #expect(assertionTypes() == ["PreventUserIdleSystemSleep"])
        second.send("start")
        first.send("end")
        await eventually({ first.status == .idle }, "the first is done")
        try await Task.sleep(for: .milliseconds(50))
        #expect(keepAwake.isHeld, "the second still works")
        #expect(assertionTypes().count == 1)

        second.send("end")
        await eventually({ !keepAwake.isHeld }, "no agent works")
        #expect(assertionTypes().isEmpty)

        first.send("start")
        await eventually({ keepAwake.isHeld }, "held again for a later turn")
        store.removeAgent(first.id)
        await eventually({ !keepAwake.isHeld }, "the working agent was removed")
        #expect(assertionTypes().isEmpty)
    }

    @Test func theSwitchReleasesAndTakesItMidTurn() async throws {
        let store = try store(turn: Self.startsThenEnds)
        let setting = Switch()
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: .temporaryDirectory)
        let keepAwake = KeepAwake(reason: reason) { setting.isOn && store.hasWorkingAgent }
        agent.send("start")
        await eventually({ keepAwake.isHeld }, "an agent works")
        setting.isOn = false
        await eventually({ !keepAwake.isHeld }, "switched off")
        #expect(assertionTypes().isEmpty)
        setting.isOn = true
        await eventually({ keepAwake.isHeld }, "switched back on")
        #expect(assertionTypes().count == 1)
    }

    @Test func theDisplayStaysOnOnlyWhileAskedAndWorking() async throws {
        let store = try store(turn: Self.startsThenEnds)
        let display = Switch(false)
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: .temporaryDirectory)
        let keepAwake = KeepAwake(reason: reason, while: { store.hasWorkingAgent }, keepsDisplayOn: { display.isOn })
        display.isOn = true
        try await Task.sleep(for: .milliseconds(50))
        #expect(assertionTypes().isEmpty, "no agent works yet")

        agent.send("start")
        await eventually({ keepAwake.isHeld }, "an agent works")
        #expect(assertionTypes().contains("PreventUserIdleDisplaySleep"))
        display.isOn = false
        await eventually({ assertionTypes() == ["PreventUserIdleSystemSleep"] }, "only the display may sleep again")
        display.isOn = true
        await eventually({ assertionTypes().contains("PreventUserIdleDisplaySleep") }, "switched on mid-turn")

        agent.send("end")
        await eventually({ !keepAwake.isHeld }, "no agent works")
        #expect(assertionTypes().isEmpty)
    }

    @Test func anAgentWaitingOnTheUserIsNotWorking() async throws {
        let approval = Approval(id: ApprovalID("a"), tool: "Bash", summary: "ls")
        let store = try store { _ in [.status(.working), .approvalRequested(approval)] }
        let agent = store.createAgent(harness: .claude, model: "haiku", folder: .temporaryDirectory)
        let keepAwake = KeepAwake(reason: reason) { store.hasWorkingAgent }
        agent.send("go")
        await eventually({ agent.status == .awaitingApproval && !keepAwake.isHeld }, "it waits for the user")
        agent.respond(to: approval.id, .allowOnce)
        await eventually({ keepAwake.isHeld }, "approved, it works again")
    }
}
