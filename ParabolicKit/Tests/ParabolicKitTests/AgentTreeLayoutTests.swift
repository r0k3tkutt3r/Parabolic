import Foundation
import Testing
@testable import ParabolicKit

@Suite struct AgentTreeLayoutTests {
    private let metrics = AgentTreeLayout.Metrics(column: 100, row: 40, treeGap: 25, margin: CGSize(width: 30, height: 20))
    private static let owner = AgentID()

    private static func node(_ name: String, _ children: [AgentTreeNode] = []) -> AgentTreeNode {
        AgentTreeNode(id: .subagent(owner: owner, call: name), name: name, model: nil, harness: .claude, status: .idle,
                      statusText: "Ready", children: children)
    }

    private static func tree(_ root: AgentTreeNode) -> AgentTree { AgentTree(root: root, project: root.name) }

    /// `count` dots, each under an earlier one picked so that branches come out very uneven.
    private static func lopsided(_ count: Int, _ prefix: String) -> AgentTree {
        var parents = [0], random: UInt64 = 7
        for i in 1..<max(count, 1) {
            random = random &* 6_364_136_223_846_793_005 &+ 1
            parents.append(Int((random >> 33) % UInt64(i)))
        }
        var children = [[AgentTreeNode]](repeating: [], count: count)
        for i in stride(from: count - 1, through: 1, by: -1) {
            children[parents[i]].insert(node("\(prefix)\(i)", children[i]), at: 0)
        }
        return tree(node("\(prefix)0", children[0]))
    }

    private static func preorder(_ node: AgentTreeNode) -> [AgentTreeNode] { [node] + node.children.flatMap(preorder) }

    private func check(_ trees: [AgentTree]) {
        let layout = AgentTreeLayout(trees, metrics: metrics)
        let nodes = trees.flatMap { Self.preorder($0.root) }
        #expect(layout.dots.map(\.id) == nodes.map(\.id), "parents first, siblings in order")
        let at = Dictionary(uniqueKeysWithValues: layout.dots.map { ($0.id, $0) })

        for (i, dot) in layout.dots.enumerated() {
            #expect(dot.center.x == metrics.margin.width + CGFloat(dot.depth) * metrics.column)
            for other in layout.dots.dropFirst(i + 1) {
                #expect(abs(dot.center.x - other.center.x) >= metrics.column || abs(dot.center.y - other.center.y) >= metrics.row,
                        "\(dot.node.name) overlaps \(other.node.name)")
            }
        }
        for node in nodes {
            let ys = node.children.compactMap { at[$0.id]?.center.y }
            #expect(ys == ys.sorted(), "\(node.name)'s children run top to bottom")
            if let first = ys.first, let last = ys.last { #expect(at[node.id]?.center.y == (first + last) / 2, "\(node.name) is centered") }
            for child in node.children {
                #expect(at[child.id]?.parent == node.id)
                #expect(at[child.id]?.depth == (at[node.id]?.depth ?? 0) + 1)
                let edge = layout.edges.first { $0.to == child.id }
                #expect(edge?.from == node.id && edge?.start == at[node.id]?.center && edge?.end == at[child.id]?.center)
            }
        }
        #expect(layout.edges.count == nodes.count - trees.count)

        #expect(layout.regions.map(\.id) == trees.map(\.id))
        #expect(layout.regions.map(\.project) == trees.map(\.project))
        var top: CGFloat = 0
        for (tree, region) in zip(trees, layout.regions) {
            let dots = Self.preorder(tree.root).compactMap { at[$0.id] }
            let leaves = dots.filter(\.node.children.isEmpty).map(\.center.y)
            #expect(zip(leaves, leaves.dropFirst()).allSatisfy { $1 - $0 == metrics.row }, "evenly spaced leaves")
            let xs = dots.map(\.center.x), ys = dots.map(\.center.y)
            #expect(region.frame.minX == 0 && region.frame.minY == top)
            #expect(region.frame.maxX == xs.max()! + metrics.margin.width)
            #expect(region.frame.minY == ys.min()! - metrics.margin.height)
            #expect(region.frame.maxY == ys.max()! + metrics.margin.height)
            top = region.frame.maxY + metrics.treeGap
        }
        #expect(layout.size.width == layout.regions.map(\.frame.maxX).max())
        #expect(layout.size.height == layout.regions.last?.frame.maxY)
    }

    @Test(arguments: [1, 2, 8, 60]) func dotsNeverOverlapAndKeepTheirOrder(count: Int) {
        check([Self.lopsided(count, "a")])
    }

    @Test func treesStackInTheOrderGiven() {
        check([Self.lopsided(8, "a"), Self.lopsided(1, "b"), Self.lopsided(60, "c")])
    }

    /// The last child's branch is the tall one, so centering on the average of the children would show.
    @Test func aParentSitsBetweenItsFirstAndLastChild() {
        let tall = Self.node("tall", [Self.node("one"), Self.node("two"), Self.node("three")])
        let layout = AgentTreeLayout([Self.tree(Self.node("root", [Self.node("first"), Self.node("second"), tall]))], metrics: metrics)
        #expect(layout.dots.map(\.node.name) == ["root", "first", "second", "tall", "one", "two", "three"])
        #expect(layout.dots.map(\.center) == [CGPoint(x: 30, y: 80), CGPoint(x: 130, y: 20), CGPoint(x: 130, y: 60),
                                              CGPoint(x: 130, y: 140), CGPoint(x: 230, y: 100), CGPoint(x: 230, y: 140),
                                              CGPoint(x: 230, y: 180)])
        #expect(layout.size == CGSize(width: 260, height: 200))
    }

    /// Never freed: freeing a chain this deep recurses, and a thread as small as the one below couldn't.
    private static let chain: AgentTree = tree((1..<5000).reversed().reduce(node("5000")) { node("\($1)", [$0]) })

    @Test func aChainThousandsDeepDoesNotOverflowTheStack() async {
        let chain = Self.chain, metrics = metrics
        let layout = await withCheckedContinuation { done in
            let thread = Thread { done.resume(returning: AgentTreeLayout([chain], metrics: metrics)) }
            thread.stackSize = 1 << 17
            thread.start()
        }
        #expect(layout.dots.count == 5000 && layout.edges.count == 4999)
        #expect(layout.dots.last?.depth == 4999)
        #expect(layout.size == CGSize(width: 4999 * 100 + 60, height: 40))
    }

    @Test func noTreesGiveAnEmptyLayout() {
        let layout = AgentTreeLayout([], metrics: metrics)
        #expect(layout.dots.isEmpty && layout.edges.isEmpty && layout.regions.isEmpty)
        #expect(layout.size == .zero)
    }
}
