import Testing
@testable import ParabolicKit

@Test func deltasAreNotPersisted() {
    #expect(!AgentEvent.assistantDelta(id: "m", text: "x").isPersisted)
    #expect(AgentEvent.assistantMessage(id: "m", text: "x").isPersisted)
}
