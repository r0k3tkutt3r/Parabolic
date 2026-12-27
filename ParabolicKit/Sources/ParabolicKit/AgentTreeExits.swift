import Foundation

/// The trees as they are on screen, without the agents that have finished. One that finishes in view shows its ring,
/// runs home along its line, and then its place closes. A parent waits for all under it, and one that gets new work is back.
public struct AgentTreeExits: Equatable, Sendable {
    /// One that got home, for its parent to show.
    public struct Landing: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let node: AgentTreeNode
        public let parent: AgentTreeNode.ID
        let date: Date
    }

    /// Seconds with the finished ring before it sets off.
    static let hold = 0.5
    /// The run home, and when in it the parent takes it in.
    public static let travel = 0.78
    static let landsAfter = 0.7
    /// How long the parent shows it.
    public static let landing = 0.9
    /// What a lead stays for after its last agent, to finish showing that.
    static let rest = 0.7
    /// All of the way out under Reduce Motion.
    public static let fade = 0.2

    private enum Stage: Equatable {
        case finished(Date)
        case leaving(Date, hasLanded: Bool)
    }

    /// What to lay out: those on their way out still have their places.
    public private(set) var trees: [AgentTree] = []
    public private(set) var landings: [Landing] = []
    /// Whether Reduce Motion is on.
    public var isStill = false
    private var all: [AgentTree] = []
    /// Only finished dots with nothing under them.
    private var stages: [AgentTreeNode.ID: Stage] = [:]
    /// Since when a lead has had nobody.
    private var alone: [AgentTreeNode.ID: Date] = [:]
    private var landed: [AgentTreeNode.ID: Int] = [:]

    public init(_ trees: [AgentTree], at now: Date) {
        all = trees
        self.trees = trees.compactMap { tree in
            let root = Self.atWork(tree.root)
            return root.isHolding ? AgentTree(root: root, project: tree.project) : nil
        }
    }

    public func isLeaving(_ id: AgentTreeNode.ID) -> Bool { if case .leaving = stages[id] { true } else { false } }

    /// How many have come home to a dot, which changes with each.
    public func landed(on id: AgentTreeNode.ID) -> Int { landed[id, default: 0] }

    /// Whether a pulse is a result its subagent takes home itself.
    public func carries(_ pulse: AgentTreePulse) -> Bool {
        guard !isStill, case .subagent = pulse.from else { return false }
        return stages[pulse.from] != nil
    }

    /// When to call `advance` next; nil while nobody is on the way out.
    public var nextChange: Date? {
        let steps = stages.values.map { stage in
            switch stage {
            case .finished(let date): date + Self.hold
            case .leaving(let date, hasLanded: false) where !isStill: date + Self.landsAfter
            case .leaving(let date, _): date + travel
            }
        }
        return (steps + alone.values.map { $0 + rest } + landings.map { $0.date + Self.landing }).min()
    }

    public mutating func advance(to now: Date) { update(all, at: now) }

    public mutating func update(_ all: [AgentTree], at now: Date) {
        self.all = all
        let shown = Set(trees.flatMap { $0.root.ids })
        let before = stages, aloneBefore = alone
        stages = [:]
        alone = [:]
        landings.removeAll { now >= $0.date + Self.landing }

        func kept(_ node: AgentTreeNode, under parent: AgentTreeNode.ID?) -> AgentTreeNode? {
            let node = node.with(node.children.compactMap { kept($0, under: node.id) })
            guard let parent, node.status == .finished, !node.isHolding else { return node }
            switch before[node.id] {
            case nil:
                guard shown.contains(node.id) else { return nil }
                stages[node.id] = .finished(now)
            case .finished(let date) where now < date + Self.hold:
                stages[node.id] = .finished(date)
            case .finished:
                stages[node.id] = .leaving(now, hasLanded: false)
                return node.with([])
            case .leaving(let date, var hasLanded):
                if !hasLanded, !isStill, now >= date + Self.landsAfter {
                    hasLanded = true
                    landings.append(Landing(id: UUID(), node: node, parent: parent, date: now))
                    landed[parent, default: 0] += 1
                }
                guard now < date + travel else { return nil }
                stages[node.id] = .leaving(date, hasLanded: hasLanded)
                return node.with([])
            }
            return node
        }

        trees = all.compactMap { tree in
            guard let root = kept(tree.root, under: nil) else { return nil }
            if !root.isHolding {
                guard shown.contains(root.id) else { return nil }
                let since = aloneBefore[root.id] ?? now
                guard now < since + rest else { return nil }
                alone[root.id] = since
            }
            return AgentTree(root: root, project: tree.project)
        }
        landed = landed.filter { shown.contains($0.key) }
    }

    private var travel: Double { isStill ? Self.fade : Self.travel }
    private var rest: Double { isStill ? 0 : Self.rest }

    /// Without the finished, but for those with others still under them.
    private static func atWork(_ node: AgentTreeNode) -> AgentTreeNode {
        node.with(node.children.map(atWork).filter { $0.status != .finished || $0.isHolding })
    }
}

private extension AgentTreeNode {
    /// Whether anyone is under it. The folded are over.
    var isHolding: Bool { children.contains { if case .earlier = $0.id { false } else { true } } }

    var ids: [ID] { [id] + children.flatMap(\.ids) }

    func with(_ children: [AgentTreeNode]) -> AgentTreeNode {
        AgentTreeNode(id: id, name: name, model: model, harness: harness, status: status, statusText: statusText,
                      children: children, folded: folded)
    }
}
