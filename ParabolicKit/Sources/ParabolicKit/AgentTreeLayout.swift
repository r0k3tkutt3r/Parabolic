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

    /// Placeholder: a row for every dot.
    public init(_ trees: [AgentTree], metrics: Metrics = Metrics()) {
        var dots: [Dot] = [], edges: [Edge] = [], regions: [Region] = []
        var y = metrics.margin.height
        func place(_ node: AgentTreeNode, under parent: Dot?) {
            let depth = parent.map { $0.depth + 1 } ?? 0
            let dot = Dot(node: node, parent: parent?.id, depth: depth,
                          center: CGPoint(x: metrics.margin.width + CGFloat(depth) * metrics.column, y: y))
            y += metrics.row
            dots.append(dot)
            if let parent { edges.append(Edge(from: parent.id, to: dot.id, start: parent.center, end: dot.center)) }
            for child in node.children { place(child, under: dot) }
        }
        for tree in trees {
            let top = y - metrics.margin.height, first = dots.count
            place(tree.root, under: nil)
            let right = dots[first...].map(\.center.x).max() ?? 0
            regions.append(Region(id: tree.id, project: tree.project,
                                  frame: CGRect(x: 0, y: top, width: right + metrics.margin.width,
                                                height: y - metrics.row + metrics.margin.height - top)))
            y += metrics.margin.height * 2 - metrics.row + metrics.treeGap
        }
        self.dots = dots; self.edges = edges; self.regions = regions
        size = CGSize(width: regions.map(\.frame.maxX).max() ?? 0, height: regions.last?.frame.maxY ?? 0)
    }
}
