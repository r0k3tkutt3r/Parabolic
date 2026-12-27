import Foundation

/// One dot of the tree: an agent, a subagent, or the failed and stopped subagents of earlier tasks as one.
public struct AgentTreeNode: Identifiable, Hashable, Sendable {
    public enum ID: Hashable, Sendable {
        case agent(AgentID)
        case subagent(owner: AgentID, call: String)
        /// The folded subagents that `parent` started; nil for those the agent itself did.
        case earlier(owner: AgentID, parent: String?)

        /// The agent whose pane shows it.
        public var owner: AgentID {
            switch self {
            case .agent(let id), .subagent(let id, _), .earlier(let id, _): id
            }
        }
    }

    public enum Status: Hashable, Sendable, CaseIterable {
        case idle, working, awaiting, finished, failed

        public var colorToken: ColorToken {
            switch self {
            case .idle: .statusIdle
            case .working: .statusWorking
            case .awaiting: .statusAwaiting
            case .finished: .statusFinished
            case .failed: .statusError
            }
        }
    }

    public let id: ID
    /// "+3" for folded subagents.
    public let name: String
    /// nil for folded subagents, and until a subagent's harness names its model.
    public let model: String?
    public let harness: HarnessKind
    public let status: Status
    /// The status in words, such as "Needs permission".
    public let statusText: String
    public let children: [AgentTreeNode]
    /// The calls of the subagents folded into it.
    let folded: Set<String>

    public init(id: ID, name: String, model: String?, harness: HarnessKind, status: Status, statusText: String,
                children: [AgentTreeNode] = [], folded: Set<String> = []) {
        self.id = id; self.name = name; self.model = model; self.harness = harness
        self.status = status; self.statusText = statusText; self.children = children; self.folded = folded
    }
}

/// An agent nobody started, with everything that came of it.
public struct AgentTree: Identifiable, Hashable, Sendable {
    public let root: AgentTreeNode
    /// The name of the root's project.
    public let project: String
    public var id: AgentTreeNode.ID { root.id }

    public init(root: AgentTreeNode, project: String) { self.root = root; self.project = project }
}

extension AgentStore {
    /// Every tree with at least two dots, the most recently active first.
    public var agentTrees: [AgentTree] {
        let projects = ProjectLabel.labels(for: workspaces.map(\.folder))
        return AgentTree.trees(of: sessions.map { session in
            AgentTree.Member(record: session.record, state: session.displayState(),
                             project: projects[session.folder] ?? session.folder.lastPathComponent,
                             subagents: session.transcript.subagents, earlier: session.transcript.earlierSubagents,
                             requests: session.transcript.subagentRequests)
        })
    }
}

extension AgentTree {
    /// One agent as the trees are built from it.
    struct Member {
        var record: AgentRecord
        var state = AgentDisplayState.ready
        var project = ""
        var subagents: [Subagent] = []
        /// The ids of those from earlier tasks.
        var earlier: Set<String> = []
        var requests: [String: [PendingRequest]] = [:]
    }

    /// Every tree with at least two dots, the most recently active first. Linear in agents and subagents, but for
    /// sorting agents by age.
    static func trees(of members: [Member]) -> [AgentTree] {
        let agents = members.sorted { $0.record.createdAt < $1.record.createdAt }
        let positions = Dictionary(agents.enumerated().map { ($1.record.id, $0) }, uniquingKeysWith: { first, _ in first })
        let forest = Forest(parents: agents.map { $0.record.parent.flatMap { positions[$0] } })
        let trees = forest.roots.compactMap { root -> (tree: AgentTree, active: Date)? in
            var active = Date.distantPast
            func node(_ i: Int) -> AgentTreeNode {
                active = max(active, agents[i].record.lastActive ?? agents[i].record.createdAt)
                return agents[i].node(over: forest.children[i].map(node))
            }
            let top = node(root)
            return top.children.isEmpty ? nil : (AgentTree(root: top, project: agents[root].project), active)
        }
        return trees.sorted { $0.active > $1.active }.map(\.tree)
    }
}

/// Who is under whom, for items listed oldest first, each with its parent's position.
private struct Forest {
    private(set) var roots: [Int] = []
    /// Oldest first, as the items are.
    private(set) var children: [[Int]]

    init(parents: [Int?]) {
        var parents = parents
        var seen = [Bool](repeating: false, count: parents.count)
        for start in parents.indices {
            var path: [Int] = [], next: Int? = start
            while let i = next, !seen[i] {
                seen[i] = true
                path.append(i)
                next = parents[i]
            }
            // Back onto this walk's own path is a circle: its oldest becomes a root.
            if let back = next, let entry = path.firstIndex(of: back), let oldest = path[entry...].min() { parents[oldest] = nil }
        }
        children = Array(repeating: [], count: parents.count)
        for (i, parent) in parents.enumerated() {
            if let parent { children[parent].append(i) } else { roots.append(i) }
        }
    }
}

extension AgentTree.Member {
    fileprivate func node(over workers: [AgentTreeNode]) -> AgentTreeNode {
        AgentTreeNode(id: .agent(record.id), name: record.name, model: record.model, harness: record.harness,
                      status: AgentTreeNode.Status(state), statusText: state.label, children: workers + subagentNodes)
    }

    /// The dots for the subagents the agent started itself, each with its own below it.
    private var subagentNodes: [AgentTreeNode] {
        let positions = Dictionary(subagents.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let forest = Forest(parents: subagents.map { $0.parentID.flatMap { positions[$0] } })

        /// `folded` is every subagent of these without a dot to itself, and `isAnyShown`, whether one has it for long:
        /// a finished one has a dot only for `AgentTreeExits` to see it out.
        func dots(_ siblings: [Int], under parent: String?) -> (nodes: [AgentTreeNode], folded: Set<String>, isAnyShown: Bool) {
            var nodes: [AgentTreeNode] = [], folded: Set<String> = [], isAnyShown = false
            for i in siblings {
                let subagent = subagents[i]
                let below = dots(forest.children[i], under: subagent.id)
                if earlier.contains(subagent.id), [.failed, .stopped].contains(subagent.status), !below.isAnyShown {
                    folded.formUnion(below.folded.union([subagent.id]))
                } else {
                    nodes.append(node(for: subagent, over: below.nodes))
                    if subagent.status != .completed || below.isAnyShown { isAnyShown = true }
                }
            }
            if !folded.isEmpty {
                nodes.append(AgentTreeNode(id: .earlier(owner: record.id, parent: parent), name: "+\(folded.count)", model: nil,
                                           harness: record.harness, status: .idle,
                                           statusText: "\(folded.count) earlier subagent\(folded.count == 1 ? "" : "s")",
                                           folded: folded))
            }
            return (nodes, folded, isAnyShown)
        }
        return dots(forest.roots, under: nil).nodes
    }

    private func node(for subagent: Subagent, over children: [AgentTreeNode]) -> AgentTreeNode {
        let (status, words): (AgentTreeNode.Status, String) = switch subagent.status {
        case .running:
            if let pending = requests[subagent.id], let first = pending.first {
                (.awaiting, AgentDisplayState.needs(first.kind, count: pending.count).label)
            } else {
                (.working, "Working…")
            }
        case .completed: (.finished, "Finished")
        case .failed: (.failed, "Failed")
        case .stopped: (.idle, "Stopped")
        }
        return AgentTreeNode(id: .subagent(owner: record.id, call: subagent.id), name: subagent.title, model: subagent.model,
                             harness: record.harness, status: status, statusText: words, children: children)
    }
}

extension AgentTreeNode.Status {
    fileprivate init(_ state: AgentDisplayState) {
        self = switch state {
        case .ready, .stopped: .idle
        case .working, .waitingForReset: .working
        case .needs, .readyToContinue: .awaiting
        case .finished: .finished
        case .failed: .failed
        }
    }
}
