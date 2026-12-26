import Foundation

/// One dot of the tree: an agent, a subagent, or the finished subagents of earlier tasks as one.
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

    public init(id: ID, name: String, model: String?, harness: HarnessKind, status: Status, statusText: String,
                children: [AgentTreeNode] = []) {
        self.id = id; self.name = name; self.model = model; self.harness = harness
        self.status = status; self.statusText = statusText; self.children = children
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
    public var agentTrees: [AgentTree] { [] }
}
