import CoreGraphics
import Foundation

/// What the tree's view works out from a layout: the fit, the curves, the way of a pulse and where the arrow keys go.

/// One cubic curve between two dots, level at both ends.
public struct AgentTreeCurve: Equatable, Sendable {
    public let start: CGPoint
    public let control1: CGPoint
    public let control2: CGPoint
    public let end: CGPoint

    /// Runs between the edges of two circles, on the sides that face each other. Two in one column are joined on their right.
    public init(from: CGPoint, radius fromRadius: CGFloat, to: CGPoint, radius toRadius: CGFloat) {
        let across = to.x - from.x
        if abs(across) <= fromRadius + toRadius {
            start = CGPoint(x: from.x + fromRadius, y: from.y)
            end = CGPoint(x: to.x + toRadius, y: to.y)
            let bulge = max(start.x, end.x) + min(72, 24 + abs(to.y - from.y) * 0.3)
            control1 = CGPoint(x: bulge, y: start.y)
            control2 = CGPoint(x: bulge, y: end.y)
        } else {
            let side: CGFloat = across > 0 ? 1 : -1
            start = CGPoint(x: from.x + side * fromRadius, y: from.y)
            end = CGPoint(x: to.x - side * toRadius, y: to.y)
            // A steep line stays level past the label under each dot. A flat one can bend sooner. Short of 1, none turns back.
            let slope = abs(end.y - start.y) / max(abs(end.x - start.x), 1)
            let reach = (end.x - start.x) * min(0.96, 0.5 + slope * 0.16)
            control1 = CGPoint(x: start.x + reach, y: start.y)
            control2 = CGPoint(x: end.x - reach, y: end.y)
        }
    }

    /// Holds the whole curve.
    public var bounds: CGRect {
        let xs = [start.x, control1.x, control2.x, end.x], ys = [start.y, end.y]
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
}

extension AgentTreeLayout {
    /// The trees at the roomy spacing, or as far towards the tight one as it takes to fit. Each direction gives way
    /// on its own. Past the tight spacing the layout is larger than the room.
    public static func fitting(_ trees: [AgentTree], in room: CGSize, roomy: Metrics, tight: Metrics) -> AgentTreeLayout {
        let most = AgentTreeLayout(trees, metrics: roomy)
        guard most.size.width > room.width || most.size.height > room.height else { return most }
        let least = AgentTreeLayout(trees, metrics: tight)
        // A size grows evenly with the spacing.
        func share(_ room: CGFloat, _ least: CGFloat, _ most: CGFloat) -> CGFloat {
            most <= room ? 1 : most > least ? max(0, (room - least) / (most - least)) : 0
        }
        let x = share(room.width, least.size.width, most.size.width)
        let y = share(room.height, least.size.height, most.size.height)
        func between(_ tight: CGFloat, _ roomy: CGFloat, _ share: CGFloat) -> CGFloat { tight + (roomy - tight) * share }
        return AgentTreeLayout(trees, metrics: Metrics(
            column: between(tight.column, roomy.column, x), row: between(tight.row, roomy.row, y),
            treeGap: between(tight.treeGap, roomy.treeGap, y),
            margin: CGSize(width: between(tight.margin.width, roomy.margin.width, x),
                           height: between(tight.margin.height, roomy.margin.height, y))))
    }

    /// The same layout in the middle of a larger room, and as large as it. A direction without room to spare stays as it is.
    public func centered(in room: CGSize) -> AgentTreeLayout {
        AgentTreeLayout(self, movedBy: CGVector(dx: max(0, (room.width - size.width) / 2).rounded(),
                                                dy: max(0, (room.height - size.height) / 2).rounded()),
                        size: CGSize(width: max(size.width, room.width), height: max(size.height, room.height)))
    }

    private init(_ layout: AgentTreeLayout, movedBy move: CGVector, size: CGSize) {
        func moved(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x + move.dx, y: point.y + move.dy) }
        dots = layout.dots.map { Dot(node: $0.node, parent: $0.parent, depth: $0.depth, center: moved($0.center)) }
        edges = layout.edges.map { Edge(from: $0.from, to: $0.to, start: moved($0.start), end: moved($0.end)) }
        regions = layout.regions.map { Region(id: $0.id, project: $0.project, frame: $0.frame.offsetBy(dx: move.dx, dy: move.dy)) }
        self.size = size
    }

    /// The way one pulse goes.
    public struct Route: Identifiable, Equatable, Sendable {
        /// The pulse's.
        public let id: UUID
        public let from: Dot
        public let to: Dot
        /// Whether the tree has a line there, in either direction.
        public let followsLine: Bool
        /// How many earlier pulses are on the same way, so they don't cover each other.
        public let queue: Int
    }

    /// None for a pulse with a dot that is gone.
    public func routes(for pulses: [AgentTreePulse]) -> [Route] {
        guard !pulses.isEmpty else { return [] }
        let byID = Dictionary(dots.map { ($0.id, $0) }) { first, _ in first }
        var queues: [[AgentTreeNode.ID]: Int] = [:]
        return pulses.compactMap { pulse in
            guard pulse.from != pulse.to, let from = byID[pulse.from], let to = byID[pulse.to] else { return nil }
            let queue = queues[[from.id, to.id], default: 0]
            queues[[from.id, to.id]] = queue + 1
            return Route(id: pulse.id, from: from, to: to, followsLine: from.parent == to.id || to.parent == from.id, queue: queue)
        }
    }

    public enum Direction: Sendable { case left, right, up, down }

    /// Where an arrow key goes from a dot: its parent, its nearest child, or the next dot in its column. nil at an edge.
    public func dot(_ direction: Direction, of id: AgentTreeNode.ID) -> Dot? {
        guard let dot = dots.first(where: { $0.id == id }) else { return nil }
        func nearest(_ candidates: [Dot]) -> Dot? {
            candidates.min { abs($0.center.y - dot.center.y) < abs($1.center.y - dot.center.y) }
        }
        return switch direction {
        case .left: dots.first { $0.id == dot.parent }
        case .right: nearest(dots.filter { $0.parent == id })
        case .up: nearest(dots.filter { $0.depth == dot.depth && $0.center.y < dot.center.y })
        case .down: nearest(dots.filter { $0.depth == dot.depth && $0.center.y > dot.center.y })
        }
    }

    /// A dot in words: name, model, status and who started it.
    public func spokenLabel(for dot: Dot) -> String {
        let starter = dot.parent.flatMap { parent in dots.first { $0.id == parent } }
        return (dot.node.summary + [starter.map { "started by \($0.node.name)" }].compactMap(\.self)).joined(separator: ", ")
    }
}

extension AgentTreeNode {
    /// The full name, the model and the status. The folded dot's words already say what its name does.
    public var summary: [String] {
        if case .earlier = id { return [statusText] }
        return [name, model.map(ModelFamily.label), statusText].compactMap(\.self)
    }
}

extension AgentTree.Member {
    /// A folded child returns along the folded dot's line to its nearest displayed ancestor.
    func visibleReturn(_ pulse: AgentTreePulse, from child: Subagent) -> AgentTreePulse? {
        guard earlier.contains(child.id) else { return pulse }
        var dots = subagentNodes
        var visible: Set<AgentTreeNode.ID> = []
        while let dot = dots.popLast() {
            visible.insert(dot.id)
            dots.append(contentsOf: dot.children)
        }
        guard !visible.contains(pulse.from) else { return pulse }

        let byCall = Dictionary(subagents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var visited: Set<String> = [child.id]
        var parent = child.parentID
        while let call = parent, !visible.contains(.subagent(owner: record.id, call: call)) {
            parent = visited.insert(call).inserted ? byCall[call]?.parentID : nil
        }
        let folded = AgentTreeNode.ID.earlier(owner: record.id, parent: parent)
        guard visible.contains(folded) else { return nil }
        let to = parent.map { AgentTreeNode.ID.subagent(owner: record.id, call: $0) } ?? .agent(record.id)
        return AgentTreePulse(id: pulse.id, from: folded, to: to)
    }
}
