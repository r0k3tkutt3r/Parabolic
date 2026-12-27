import Foundation
import Testing
@testable import ParabolicKit

/// When a finished agent leaves the tree, and what stays.
@Suite struct AgentTreeExitsTests {
    private typealias Exits = AgentTreeExits
    private static let owner = AgentID()
    private let start = Date(timeIntervalSince1970: 1000)
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    private static func id(_ name: String) -> AgentTreeNode.ID { .subagent(owner: owner, call: name) }
    private func node(_ name: String, _ status: AgentTreeNode.Status = .working, _ children: [AgentTreeNode] = []) -> AgentTreeNode {
        AgentTreeNode(id: Self.id(name), name: name, model: nil, harness: .claude, status: status, statusText: "", children: children)
    }
    private var fold: AgentTreeNode {
        AgentTreeNode(id: .earlier(owner: Self.owner, parent: nil), name: "+1", model: nil, harness: .claude, status: .idle, statusText: "")
    }
    private func tree(_ root: AgentTreeNode) -> [AgentTree] { [AgentTree(root: root, project: "p")] }

    private func outline(_ node: AgentTreeNode) -> String {
        node.children.isEmpty ? node.name : "\(node.name)(\(node.children.map(outline).joined(separator: ",")))"
    }
    private func shown(_ exits: Exits) -> [String] { exits.trees.map { outline($0.root) } }

    /// Every step from here to `end`, each when it is due, as the view takes them.
    private func run(_ exits: inout Exits, until end: Double) {
        while let next = exits.nextChange, next <= at(end) { exits.advance(to: next) }
    }

    @Test func aFinishedAgentShowsItsRingThenRunsHomeThenItsPlaceCloses() {
        var exits = Exits(tree(node("lead", .working, [node("a"), node("b")])), at: start)
        exits.update(tree(node("lead", .working, [node("a", .finished), node("b")])), at: at(1))
        #expect(shown(exits) == ["lead(a,b)"] && !exits.isLeaving(Self.id("a")), "the ring turns first")

        run(&exits, until: 1 + Exits.hold)
        #expect(shown(exits) == ["lead(a,b)"] && exits.isLeaving(Self.id("a")) && !exits.isLeaving(Self.id("b")))
        #expect(exits.landings.isEmpty)

        run(&exits, until: 1 + Exits.hold + Exits.landsAfter)
        #expect(exits.landings.map(\.parent) == [Self.id("lead")] && exits.landings.map(\.node.name) == ["a"])
        #expect(shown(exits) == ["lead(a,b)"], "its place is held until it is home")

        run(&exits, until: 1 + Exits.hold + Exits.travel)
        #expect(shown(exits) == ["lead(b)"])
        run(&exits, until: 10)
        #expect(exits.landings.isEmpty && exits.nextChange == nil, "nothing is left to wait for")
        #expect(exits.landed(on: Self.id("lead")) == 1)
    }

    @Test func whatHadFinishedBeforeTheTreeOpenedIsNeverShown() {
        let exits = Exits(tree(node("lead", .working, [node("a", .finished), node("b")])), at: start)
        #expect(shown(exits) == ["lead(b)"])
        #expect(exits.nextChange == nil)
        #expect(shown(Exits(tree(node("lead", .working, [node("a", .finished)])), at: start)) == [])
    }

    @Test(arguments: [AgentTreeNode.Status.idle, .working, .awaiting, .failed])
    func onlyFinishedAgentsLeave(status: AgentTreeNode.Status) {
        var exits = Exits(tree(node("lead", .working, [node("a")])), at: start)
        exits.update(tree(node("lead", .working, [node("a", status)])), at: at(1))
        #expect(exits.nextChange == nil)
        #expect(shown(exits) == ["lead(a)"])
    }

    @Test func aFinishedParentStaysUntilAllUnderItHaveLeft() {
        var exits = Exits(tree(node("lead", .working, [node("a", .working, [node("a1")]), node("b")])), at: start)
        exits.update(tree(node("lead", .working, [node("a", .finished, [node("a1")]), node("b")])), at: at(1))
        #expect(exits.nextChange == nil && shown(exits) == ["lead(a(a1),b)"])

        exits.update(tree(node("lead", .working, [node("a", .finished, [node("a1", .finished)]), node("b")])), at: at(5))
        run(&exits, until: 5 + Exits.hold + Exits.travel)
        #expect(shown(exits) == ["lead(a,b)"] && !exits.isLeaving(Self.id("a")))
        run(&exits, until: 5 + 2 * (Exits.hold + Exits.travel))
        #expect(shown(exits) == ["lead(b)"])
    }

    /// The fold counts what is over, so it keeps nobody and no tree.
    @Test func theFoldedDotHoldsNobodyBack() {
        var exits = Exits(tree(node("lead", .working, [node("a", .working, [fold]), node("b")])), at: start)
        #expect(shown(exits) == ["lead(a(+1),b)"])
        exits.update(tree(node("lead", .working, [node("a", .finished, [fold]), node("b")])), at: at(1))
        run(&exits, until: 1 + Exits.hold)
        #expect(shown(exits) == ["lead(a,b)"], "it goes as its agent sets off")
        run(&exits, until: 10)
        #expect(shown(exits) == ["lead(b)"])
        #expect(shown(Exits(tree(node("lead", .working, [fold])), at: start)) == [])
    }

    @Test(arguments: [AgentTreeNode.Status.working, .finished])
    func aLeadGoesShortlyAfterItsLastAgentIsHome(lead: AgentTreeNode.Status) {
        var exits = Exits(tree(node("lead", .working, [node("a")])), at: start)
        exits.update(tree(node("lead", lead, [node("a", .finished)])), at: at(1))
        let home = 1 + Exits.hold + Exits.travel
        run(&exits, until: home)
        #expect(shown(exits) == ["lead"] && !exits.isLeaving(Self.id("lead")), "it has no line to run along")
        run(&exits, until: home + Exits.rest)
        #expect(shown(exits) == [])
        run(&exits, until: 10)
        #expect(exits.nextChange == nil)
    }

    @Test(arguments: [0.2, 0.9, 4])
    func newWorkBringsAnAgentBackHoweverFarItGot(after: Double) {
        var exits = Exits(tree(node("lead", .working, [node("a"), node("b")])), at: start)
        exits.update(tree(node("lead", .working, [node("a", .finished), node("b")])), at: at(1))
        run(&exits, until: 1 + after)
        exits.update(tree(node("lead", .working, [node("a"), node("b")])), at: at(1 + after))
        #expect(shown(exits) == ["lead(a,b)"] && !exits.isLeaving(Self.id("a")))
        run(&exits, until: 20)
        #expect(shown(exits) == ["lead(a,b)"])

        exits.update(tree(node("lead", .working, [node("a", .finished), node("b")])), at: at(20))
        #expect(!exits.isLeaving(Self.id("a")), "the next time starts from the ring again")
        run(&exits, until: 20 + Exits.hold)
        #expect(exits.isLeaving(Self.id("a")))
    }

    @Test func aRemovedAgentIsGoneAtOnce() {
        var exits = Exits(tree(node("lead", .working, [node("a"), node("b")])), at: start)
        exits.update(tree(node("lead", .working, [node("b")])), at: at(1))
        #expect(shown(exits) == ["lead(b)"] && exits.landings.isEmpty && exits.nextChange == nil)
    }

    @Test func aSubagentsResultGoesWithItUnlessItStays() {
        let pulse = AgentTreePulse(from: Self.id("a"), to: Self.id("lead"))
        var exits = Exits(tree(node("lead", .working, [node("a", .working, [node("a1")]), node("b")])), at: start)
        #expect(!exits.carries(pulse))
        exits.update(tree(node("lead", .working, [node("a", .finished, [node("a1")]), node("b")])), at: at(1))
        #expect(!exits.carries(pulse), "it stays for the one under it, so its result needs a pulse")
        exits.update(tree(node("lead", .working, [node("a", .finished), node("b")])), at: at(2))
        #expect(exits.carries(pulse))
        #expect(!exits.carries(AgentTreePulse(from: Self.id("lead"), to: Self.id("a"))))
    }

    @Test func withReducedMotionItOnlyFades() {
        let pulse = AgentTreePulse(from: Self.id("a"), to: Self.id("lead"))
        var exits = Exits(tree(node("lead", .working, [node("a"), node("b")])), at: start)
        exits.isStill = true
        exits.update(tree(node("lead", .working, [node("a", .finished), node("b")])), at: at(1))
        #expect(!exits.carries(pulse), "no drop will")
        run(&exits, until: 1 + Exits.hold + Exits.fade)
        #expect(shown(exits) == ["lead(b)"])
        #expect(exits.landings.isEmpty && exits.landed(on: Self.id("lead")) == 0)
    }

    /// A clock that wakes the view a moment early must not leave a step undone.
    @Test func anEarlyWakeIsAskedForAgain() throws {
        var exits = Exits(tree(node("lead", .working, [node("a"), node("b")])), at: start)
        exits.update(tree(node("lead", .working, [node("a", .finished), node("b")])), at: at(1))
        let due = try #require(exits.nextChange)
        exits.advance(to: due.addingTimeInterval(-0.01))
        #expect(exits.nextChange == due && !exits.isLeaving(Self.id("a")))
        exits.advance(to: due)
        #expect(exits.isLeaving(Self.id("a")))
    }
}
