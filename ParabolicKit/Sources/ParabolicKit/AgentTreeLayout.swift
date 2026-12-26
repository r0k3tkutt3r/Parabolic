import CoreGraphics
import Foundation

/// Where every dot and line goes. One coordinate space holds all the trees, stacked in the order given.
public struct AgentTreeLayout: Equatable, Sendable {
    public struct Metrics: Equatable, Sendable {
        /// Between the centers of neighboring columns.
        public var column: CGFloat
        /// Between the centers of neighboring leaves.
        public var row: CGFloat
        /// Added between two trees.
        public var treeGap: CGFloat
        /// From the outermost centers to the edges, with room for a dot and its label.
        public var margin: CGSize

        public init(column: CGFloat = 190, row: CGFloat = 88, treeGap: CGFloat = 56, margin: CGSize = CGSize(width: 90, height: 64)) {
            self.column = column; self.row = row; self.treeGap = treeGap; self.margin = margin
        }
    }

    public struct Dot: Identifiable, Equatable, Sendable {
        public let node: AgentTreeNode
        public let parent: AgentTreeNode.ID?
        /// 0 for a root.
        public let depth: Int
        public let center: CGPoint
        public var id: AgentTreeNode.ID { node.id }
    }

    /// The line to a dot from its parent.
    public struct Edge: Identifiable, Equatable, Sendable {
        public let from: AgentTreeNode.ID
        public let to: AgentTreeNode.ID
        public let start: CGPoint
        public let end: CGPoint
        public var id: AgentTreeNode.ID { to }
    }

    /// The area one tree covers, for its title.
    public struct Region: Identifiable, Equatable, Sendable {
        public let id: AgentTreeNode.ID
        public let project: String
        public let frame: CGRect
    }

    /// Parents before their children, siblings top to bottom: the order the keyboard and VoiceOver go in.
    public let dots: [Dot]
    public let edges: [Edge]
    public let regions: [Region]
    public let size: CGSize

    public init(_ trees: [AgentTree], metrics: Metrics = Metrics()) {
        var dots: [Dot] = [], edges: [Edge] = [], regions: [Region] = []
        var top: CGFloat = 0
        for tree in trees {
            // A stack, not recursion, which a chain thousands deep would overflow.
            var order: [(node: AgentTreeNode, parent: Int?, depth: Int)] = []
            var waiting = [(node: tree.root, parent: Int?.none, depth: 0)]
            while let next = waiting.popLast() {
                for child in next.node.children.reversed() { waiting.append((child, order.count, next.depth + 1)) }
                order.append(next)
            }
            // Leaves take the rows in turn.
            var ys = [CGFloat](repeating: 0, count: order.count)
            var bottom = top + metrics.margin.height
            for (i, entry) in order.enumerated() where entry.node.children.isEmpty {
                ys[i] = bottom
                bottom += metrics.row
            }
            bottom += metrics.margin.height - metrics.row
            // Backwards, a parent's children are all placed before it, the last of them first.
            var first = ys, last = [CGFloat?](repeating: nil, count: order.count)
            for i in order.indices.reversed() {
                if let end = last[i] { ys[i] = (first[i] + end) / 2 }
                guard let parent = order[i].parent else { continue }
                first[parent] = ys[i]
                if last[parent] == nil { last[parent] = ys[i] }
            }
            let start = dots.count
            var right: CGFloat = 0
            for (i, entry) in order.enumerated() {
                let parent = entry.parent.map { dots[start + $0] }
                let dot = Dot(node: entry.node, parent: parent?.id, depth: entry.depth,
                              center: CGPoint(x: metrics.margin.width + CGFloat(entry.depth) * metrics.column, y: ys[i]))
                right = max(right, dot.center.x)
                dots.append(dot)
                if let parent { edges.append(Edge(from: parent.id, to: dot.id, start: parent.center, end: dot.center)) }
            }
            regions.append(Region(id: tree.id, project: tree.project,
                                  frame: CGRect(x: 0, y: top, width: right + metrics.margin.width, height: bottom - top)))
            top = bottom + metrics.treeGap
        }
        self.dots = dots; self.edges = edges; self.regions = regions
        size = CGSize(width: regions.map(\.frame.maxX).max() ?? 0, height: regions.last?.frame.maxY ?? 0)
    }
}
