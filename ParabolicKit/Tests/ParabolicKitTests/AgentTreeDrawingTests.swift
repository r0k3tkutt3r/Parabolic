import CoreGraphics
import Foundation
import Testing
@testable import ParabolicKit

/// The fit, the curves, a pulse's way, the arrow keys and what a dot says, all judged by where the layout put the dots.
@Suite struct AgentTreeDrawingTests {
    private static let owner = AgentID()
    private let roomy = AgentTreeLayout.Metrics(column: 200, row: 90, treeGap: 40, margin: CGSize(width: 90, height: 60))
    private let tight = AgentTreeLayout.Metrics(column: 120, row: 70, treeGap: 20, margin: CGSize(width: 60, height: 50))

    private func id(_ name: String) -> AgentTreeNode.ID { .subagent(owner: Self.owner, call: name) }

    private func node(_ name: String, model: String? = "opus", _ children: [AgentTreeNode] = []) -> AgentTreeNode {
        AgentTreeNode(id: id(name), name: name, model: model, harness: .claude, status: .working, statusText: "Working…", children: children)
    }

    /// Two trees: a over b (over d and e) and c, and x over y.
    private var trees: [AgentTree] {
        [AgentTree(root: node("a", [node("b", [node("d"), node("e")]), node("c")]), project: "one"),
         AgentTree(root: node("x", [node("y")]), project: "two")]
    }

    // MARK: Fit

    @Test func withRoomTheTreesKeepTheRoomySpacing() {
        let layout = AgentTreeLayout.fitting(trees, in: CGSize(width: 5000, height: 5000), roomy: roomy, tight: tight)
        #expect(layout == AgentTreeLayout(trees, metrics: roomy))
    }

    @Test func eachDirectionShrinksOnItsOwnAndOnlyAsFarAsItMust() {
        let most = AgentTreeLayout(trees, metrics: roomy).size, least = AgentTreeLayout(trees, metrics: tight).size
        let narrow = CGSize(width: (most.width + least.width) / 2, height: most.height)
        let layout = AgentTreeLayout.fitting(trees, in: narrow, roomy: roomy, tight: tight)
        #expect(abs(layout.size.width - narrow.width) < 0.01)
        #expect(abs(layout.size.height - most.height) < 0.01)

        let low = CGSize(width: most.width, height: (most.height + least.height) / 2)
        let lower = AgentTreeLayout.fitting(trees, in: low, roomy: roomy, tight: tight)
        #expect(abs(lower.size.height - low.height) < 0.01)
        #expect(abs(lower.size.width - most.width) < 0.01)
    }

    @Test func withoutRoomItStopsAtTheTightSpacingAndOverflows() {
        let layout = AgentTreeLayout.fitting(trees, in: CGSize(width: 50, height: 50), roomy: roomy, tight: tight)
        let least = AgentTreeLayout(trees, metrics: tight)
        #expect(layout.size.width == least.size.width && layout.size.height == least.size.height)
        #expect(layout.size.width > 50)
    }

    @Test func aSmallTreeSitsInTheMiddleAndIsNotBlownUp() throws {
        let layout = AgentTreeLayout(trees, metrics: roomy)
        let room = CGSize(width: layout.size.width + 200, height: layout.size.height + 100)
        let centered = layout.centered(in: room)
        #expect(centered.size == room)
        #expect(centered.dots.map(\.center) == layout.dots.map { CGPoint(x: $0.center.x + 100, y: $0.center.y + 50) })
        #expect(centered.edges.map(\.start) == layout.edges.map { CGPoint(x: $0.start.x + 100, y: $0.start.y + 50) })
        #expect(centered.edges.map(\.end) == layout.edges.map { CGPoint(x: $0.end.x + 100, y: $0.end.y + 50) })
        #expect(centered.regions.map(\.frame) == layout.regions.map { $0.frame.offsetBy(dx: 100, dy: 50) })
    }

    @Test func aTreeLargerThanItsRoomStartsAtTheCorner() {
        let layout = AgentTreeLayout(trees, metrics: roomy)
        #expect(layout.centered(in: CGSize(width: 10, height: 10)) == layout)
        let wide = layout.centered(in: CGSize(width: layout.size.width + 50, height: 10))
        #expect(wide.dots[0].center == CGPoint(x: layout.dots[0].center.x + 25, y: layout.dots[0].center.y))
        #expect(wide.size.height == layout.size.height)
    }

    // MARK: Curves

    @Test func aLineLeavesAndArrivesLevelAtTheFacingEdges() {
        let from = CGPoint(x: 100, y: 100)
        for to in [CGPoint(x: 300, y: 400), CGPoint(x: 300, y: 20), CGPoint(x: -100, y: 180)] {
            let curve = AgentTreeCurve(from: from, radius: 20, to: to, radius: 10)
            let side: CGFloat = to.x > from.x ? 1 : -1
            #expect(curve.start == CGPoint(x: 100 + side * 20, y: 100))
            #expect(curve.end == CGPoint(x: to.x - side * 10, y: to.y))
            #expect(curve.control1.y == curve.start.y && curve.control2.y == curve.end.y)
            // The way each end points, which is what keeps it from entering a dot from behind.
            #expect((curve.control1.x - curve.start.x) * side > 0 && (curve.end.x - curve.control2.x) * side > 0)
        }
    }

    @Test func aLineNeverTurnsBackOnItsWay() {
        let curve = AgentTreeCurve(from: .zero, radius: 20, to: CGPoint(x: 190, y: 500), radius: 12)
        let xs = stride(from: 0.0, through: 1, by: 0.01).map { t -> CGFloat in
            let u = 1 - t
            return u * u * u * curve.start.x + 3 * u * u * t * curve.control1.x + 3 * u * t * t * curve.control2.x + t * t * t * curve.end.x
        }
        #expect(zip(xs, xs.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func twoDotsInOneColumnAreJoinedAroundTheirRight() {
        let curve = AgentTreeCurve(from: CGPoint(x: 50, y: 0), radius: 20, to: CGPoint(x: 50, y: 300), radius: 10)
        #expect(curve.start == CGPoint(x: 70, y: 0) && curve.end == CGPoint(x: 60, y: 300))
        #expect(curve.control1.x > 70 && curve.control2.x == curve.control1.x)
        #expect(curve.bounds.contains(curve.control1) || curve.bounds.maxX == curve.control1.x)
    }

    // MARK: Pulses

    @Test func aPulseFollowsALineEitherWayAndIsLooseWithoutOne() throws {
        let layout = AgentTreeLayout(trees, metrics: roomy)
        let down = AgentTreePulse(from: id("a"), to: id("b")), up = AgentTreePulse(from: id("b"), to: id("a"))
        let across = AgentTreePulse(from: id("a"), to: id("d")), between = AgentTreePulse(from: id("c"), to: id("y"))
        let routes = layout.routes(for: [down, up, across, between])
        #expect(routes.map(\.id) == [down.id, up.id, across.id, between.id])
        #expect(routes.map(\.followsLine) == [true, true, false, false])
        #expect(routes.map(\.from.id) == [id("a"), id("b"), id("a"), id("c")])
        #expect(routes.map(\.to.id) == [id("b"), id("a"), id("d"), id("y")])
    }

    @Test func aPulseWithADotThatIsGoneHasNoWay() {
        let layout = AgentTreeLayout(trees, metrics: roomy)
        #expect(layout.routes(for: [AgentTreePulse(from: id("a"), to: id("gone")), AgentTreePulse(from: id("gone"), to: id("a")),
                                    AgentTreePulse(from: id("a"), to: id("a"))]).isEmpty)
    }

    @Test func pulsesTheSameWayQueueAndOppositeOnesDoNot() {
        let layout = AgentTreeLayout(trees, metrics: roomy)
        let routes = layout.routes(for: [AgentTreePulse(from: id("a"), to: id("b")), AgentTreePulse(from: id("a"), to: id("b")),
                                         AgentTreePulse(from: id("b"), to: id("a")), AgentTreePulse(from: id("a"), to: id("c"))])
        #expect(routes.map(\.queue) == [0, 1, 0, 0])
    }

    // MARK: Arrow keys

    @Test func theArrowKeysFollowTheTree() {
        let layout = AgentTreeLayout(trees, metrics: roomy)
        #expect(layout.dot(.left, of: id("b"))?.id == id("a"))
        #expect(layout.dot(.right, of: id("x"))?.id == id("y"))
        #expect(layout.dot(.down, of: id("d"))?.id == id("e"))
        #expect(layout.dot(.up, of: id("e"))?.id == id("d"))
        // Down a column into the next tree.
        #expect(layout.dot(.down, of: id("a"))?.id == id("x"))
        #expect(layout.dot(.down, of: id("c"))?.id == id("y"))
    }

    @Test func theArrowKeysStopAtTheEdgesAndAtADotThatIsGone() {
        let layout = AgentTreeLayout(trees, metrics: roomy)
        #expect(layout.dot(.left, of: id("a")) == nil)
        #expect(layout.dot(.up, of: id("a")) == nil)
        #expect(layout.dot(.right, of: id("d")) == nil)
        #expect(layout.dot(.down, of: id("x")) == nil)
        #expect(layout.dot(.left, of: id("gone")) == nil)
    }

    @Test func theArrowKeysReachEveryDot() {
        let layout = AgentTreeLayout(trees, metrics: roomy)
        var reached: Set = [layout.dots[0].id], next = [layout.dots[0].id]
        while let id = next.popLast() {
            for direction in [AgentTreeLayout.Direction.left, .right, .up, .down] {
                if let dot = layout.dot(direction, of: id), reached.insert(dot.id).inserted { next.append(dot.id) }
            }
        }
        #expect(reached == Set(layout.dots.map(\.id)))
    }

    // MARK: Words

    @Test func rightGoesToTheChildBesideTheDotNotTheFirst() {
        let layout = AgentTreeLayout([AgentTree(root: node("a", [node("top"), node("middle"), node("bottom")]), project: "one")], metrics: roomy)
        #expect(layout.dot(.right, of: id("a"))?.id == id("middle"))
    }

    /// A subagent of an earlier task folds in the moment it finishes, as its result sets off.
    @Test func aResultWhoseDotHasFoldedLeavesFromTheFoldedOne() {
        func fold(_ call: String, under parent: String?) -> AgentTreeNode {
            AgentTreeNode(id: .earlier(owner: Self.owner, parent: parent), name: "+1", model: nil, harness: .claude, status: .idle,
                          statusText: "", folded: [call])
        }
        let layout = AgentTreeLayout([AgentTree(root: node("a", [node("b", [fold("inner", under: "b")]), fold("outer", under: nil)]), project: "one")], metrics: roomy)
        let toRoot = AgentTreePulse(from: id("outer"), to: id("a")), toChild = AgentTreePulse(from: id("inner"), to: id("b"))
        let routes = layout.routes(for: [toRoot, toChild])
        #expect(routes.map(\.from.id) == [.earlier(owner: Self.owner, parent: nil), .earlier(owner: Self.owner, parent: "b")])
        #expect(routes.map(\.followsLine) == [true, true])
        // One that isn't among the folded, or is another agent's, is really gone.
        #expect(layout.routes(for: [AgentTreePulse(from: id("gone"), to: id("a")),
                                    AgentTreePulse(from: .subagent(owner: AgentID(), call: "outer"), to: id("a")),
                                    AgentTreePulse(from: .agent(AgentID()), to: id("a"))]).isEmpty)
    }

    @Test func eachStatusHasTheThemesOwnColor() {
        #expect(AgentTreeNode.Status.allCases.map(\.colorToken) == [.statusIdle, .statusWorking, .statusAwaiting, .statusFinished, .statusError])
    }

    @Test func aDotSaysItsNameModelStatusAndWhoStartedIt() throws {
        let fold = AgentTreeNode(id: .earlier(owner: Self.owner, parent: nil), name: "+3", model: nil, harness: .claude, status: .idle,
                                 statusText: "3 earlier subagents")
        let layout = AgentTreeLayout([AgentTree(root: node("a", [node("b", model: nil), fold]), project: "one")], metrics: roomy)
        #expect(layout.dots.map(layout.spokenLabel) == [
            "a, Opus, Working…", "b, Working…, started by a", "3 earlier subagents, started by a"])
    }
}
