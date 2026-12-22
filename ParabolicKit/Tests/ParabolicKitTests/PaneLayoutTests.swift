import Foundation
import Testing
@testable import ParabolicKit

@Suite struct PaneLayoutTests {
    private let a = AgentID(), b = AgentID(), c = AgentID(), d = AgentID()

    private func shape(_ node: PaneLayout.Node, _ names: [AgentID: String]) -> String {
        switch node {
        case .pane(let pane): pane.agent.flatMap { names[$0] } ?? "_"
        case .split(let axis, let children, _):
            "\(axis)(" + children.map { shape($0, names) }.joined(separator: " ") + ")"
        }
    }

    private var names: [AgentID: String] { [a: "A", b: "B", c: "C", d: "D"] }

    @Test func splittingTwiceAcrossAxesMakesATwoByTwoGrid() {
        var layout = PaneLayout(.agent(a))
        layout.split(.row, content: .agent(b))
        #expect(layout.focusedAgent == b, "the new pane takes focus")
        layout.split(.column, content: .agent(c))
        layout.focus(index: 0)
        layout.split(.column, content: .agent(d))
        #expect(shape(layout.root, names) == "column(A D) column(B C)".wrapped("row"))
    }

    @Test func eightPanesAreTheMost() {
        var layout = PaneLayout(.agent(a))
        for _ in 1..<8 { layout.split(.row, content: .newChat(folder: nil)) }
        #expect(layout.panes.count == 8 && !layout.canSplit)
        layout.split(.row, content: .newChat(folder: nil))
        #expect(layout.open(.browser(a), beside: a) == .paneLimit)
        #expect(layout.panes.count == 8, "a ninth pane is refused")
    }

    @Test func splittingAlongTheSameAxisAddsASiblingNotANest() {
        var layout = PaneLayout(.agent(a))
        layout.split(.row, content: .agent(b))
        layout.split(.row, content: .agent(c))
        #expect(shape(layout.root, names) == "row(A B C)")
        layout.focus(index: 0)
        layout.split(.row, content: .agent(d))
        #expect(shape(layout.root, names) == "row(A D B C)", "inserted right of the focused pane")
    }

    @Test func closingCollapsesItsSplitAndFocusesTheNeighbour() {
        var layout = PaneLayout(.agent(a))
        layout.split(.column, content: .agent(b))
        layout.focus(index: 0)
        layout.split(.row, content: .agent(c))
        #expect(shape(layout.root, names) == "column(row(A C) B)")
        layout.close(layout.focused.id)
        #expect(shape(layout.root, names) == "column(A B)")
        #expect(layout.focusedAgent == a)
        layout.close(layout.panes[0].id)
        #expect(shape(layout.root, names) == "B")
        layout.close(layout.panes[0].id)
        #expect(layout.panes.count == 1, "the last pane stays")
    }

    @Test func closingAnInnerSplitFlattensItIntoAParentOfTheSameAxis() {
        var layout = PaneLayout(.agent(a))
        layout.split(.row, content: .agent(b))
        layout.split(.column, content: .agent(c))
        layout.split(.row, content: .agent(d))
        #expect(shape(layout.root, names) == "row(A column(B row(C D)))")
        layout.focus(index: 1)
        layout.close(layout.focused.id)
        #expect(shape(layout.root, names) == "row(A C D)")
    }

    @Test func showingAnAgentAlreadyOnScreenFocusesItsPane() {
        var layout = PaneLayout(.agent(a))
        layout.split(.row, content: .agent(b))
        layout.show(a)
        #expect(layout.focusedAgent == a)
        #expect(layout.panes.map(\.agent) == [a, b], "nothing moved")
        layout.show(c)
        #expect(layout.panes.map(\.agent) == [c, b], "an agent not on screen replaces the focused pane")
    }

    @Test func panesOfRemovedAgentsBecomeNewChats() throws {
        var layout = PaneLayout(.agent(a))
        layout.split(.row, content: .agent(b))
        layout.keepAgents { $0 != b }
        #expect(layout.panes.map(\.content) == [.agent(a), .newChat(folder: nil)])
        let decoded = try JSONDecoder().decode(PaneLayout.self, from: JSONEncoder().encode(layout))
        #expect(decoded == layout)
    }
}

private extension String {
    func wrapped(_ axis: String) -> String { "\(axis)(\(self))" }

    @Test func rawOutputBelongsToThePaneAndSurvivesASave() throws {
        var layout = PaneLayout(.agent(AgentID()))
        let first = layout.focusedID
        layout.split(.row, content: .agent(AgentID()))
        layout.toggleRawOutput(in: first)
        #expect(layout.panes.map(\.showsRawOutput) == [true, false])
        layout.set(.agent(AgentID()), in: first)
        #expect(layout.panes[0].showsRawOutput, "showing another agent keeps the pane's choice")
        let restored = try JSONDecoder().decode(PaneLayout.self, from: JSONEncoder().encode(layout))
        #expect(restored == layout)
        layout.toggleRawOutput(in: first)
        #expect(layout.panes.map(\.showsRawOutput) == [false, false])
    }

    @Test func aLayoutSavedBeforeRawOutputStillLoads() throws {
        let id = UUID().uuidString, agent = UUID().uuidString
        let saved = #"{"focusedID":"\#(id)","root":{"pane":{"_0":{"id":"\#(id)","content":{"agent":{"_0":{"raw":"\#(agent)"}}}}}}}"#
        let layout = try JSONDecoder().decode(PaneLayout.self, from: Data(saved.utf8))
        #expect(layout.focused.showsRawOutput == false)
        #expect(layout.focusedAgent?.raw.uuidString == agent)
    }
}
