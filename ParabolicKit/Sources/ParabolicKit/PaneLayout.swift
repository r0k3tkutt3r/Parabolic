import Foundation

/// The window's panes: a tree of row and column splits whose leaves are panes, one of them focused.
/// Splitting along the axis a pane already sits in adds a sibling, so three panes in a row share
/// the width equally instead of nesting halves.
public struct PaneLayout: Codable, Equatable, Sendable {
    public static let maxPanes = 4

    public enum Axis: String, Codable, Sendable {
        /// Side by side.
        case row
        /// Stacked.
        case column
    }

    public enum Content: Codable, Hashable, Sendable {
        case agent(AgentID)
        /// A new chat in progress, with the project it starts in.
        case newChat(folder: URL?)
    }

    public struct Pane: Identifiable, Codable, Hashable, Sendable {
        public let id: UUID
        public var content: Content
        /// Set while the pane shows tool output unfiltered. nil is off, and what older saved layouts hold.
        private var raw: Bool?
        public var showsRawOutput: Bool {
            get { raw == true }
            set { raw = newValue ? true : nil }
        }
        public init(id: UUID = UUID(), content: Content) { self.id = id; self.content = content }

        public var agent: AgentID? {
            if case .agent(let id) = content { id } else { nil }
        }
    }

    public indirect enum Node: Codable, Equatable, Sendable, Identifiable {
        case pane(Pane)
        case split(Axis, [Node])

        /// The first pane's id: unique among siblings, and stable while that pane stays.
        public var id: UUID { panes[0].id }

        public var panes: [Pane] {
            switch self {
            case .pane(let pane): [pane]
            case .split(_, let children): children.flatMap(\.panes)
            }
        }
    }

    public private(set) var root: Node
    public private(set) var focusedID: UUID

    public init(_ content: Content = .newChat(folder: nil)) {
        let pane = Pane(content: content)
        root = .pane(pane)
        focusedID = pane.id
    }

    /// Panes in reading order of the tree; ⌘1 is the first.
    public var panes: [Pane] { root.panes }
    public var focused: Pane { panes.first { $0.id == focusedID } ?? panes[0] }
    public var focusedAgent: AgentID? { focused.agent }
    public var canSplit: Bool { panes.count < Self.maxPanes }

    /// Opens a pane beside (`.row`) or below (`.column`) the focused one, and focuses it.
    public mutating func split(_ axis: Axis, content: Content) {
        guard canSplit else { return }
        let pane = Pane(content: content)
        root = root.inserting(pane, after: focusedID, along: axis)
        focusedID = pane.id
    }

    /// Closes a pane; the last pane stays. Focus moves to the pane before it.
    public mutating func close(_ id: UUID) {
        let order = panes
        guard order.count > 1, let index = order.firstIndex(where: { $0.id == id }) else { return }
        root = root.removing(id)!.flattened
        if focusedID == id { focusedID = order[index == 0 ? 1 : index - 1].id }
    }

    public mutating func focus(_ id: UUID) {
        if panes.contains(where: { $0.id == id }) { focusedID = id }
    }

    /// Focuses the nth pane, counting from zero.
    public mutating func focus(index: Int) {
        let order = panes
        if order.indices.contains(index) { focusedID = order[index].id }
    }

    /// Focuses the pane already showing the agent, or shows it in the focused pane.
    public mutating func show(_ agent: AgentID) {
        if let pane = panes.first(where: { $0.agent == agent }) {
            focusedID = pane.id
        } else {
            set(.agent(agent), in: focusedID)
        }
    }

    public mutating func set(_ content: Content, in id: UUID) {
        update(id) { $0.content = content }
    }

    /// Switches a pane between filtered and raw tool output. The choice stays with the pane when
    /// it shows another agent.
    public mutating func toggleRawOutput(in id: UUID) {
        update(id) { $0.showsRawOutput.toggle() }
    }

    private mutating func update(_ id: UUID, _ change: (inout Pane) -> Void) {
        root = root.mapPanes { pane in
            var pane = pane
            if pane.id == id { change(&pane) }
            return pane
        }
    }

    /// Panes showing an agent that no longer exists become new chats.
    public mutating func keepAgents(_ exists: (AgentID) -> Bool) {
        root = root.mapPanes { pane in
            guard let agent = pane.agent, !exists(agent) else { return pane }
            var emptied = pane
            emptied.content = .newChat(folder: nil)
            return emptied
        }
    }
}

extension PaneLayout.Node {
    fileprivate func inserting(_ new: PaneLayout.Pane, after id: UUID, along axis: PaneLayout.Axis) -> Self {
        switch self {
        case .pane(let pane):
            return pane.id == id ? .split(axis, [self, .pane(new)]) : self
        case .split(let own, var children):
            if own == axis, let index = children.firstIndex(where: { if case .pane(let p) = $0 { p.id == id } else { false } }) {
                children.insert(.pane(new), at: index + 1)
                return .split(own, children)
            }
            return .split(own, children.map { $0.inserting(new, after: id, along: axis) })
        }
    }

    /// nil when nothing is left.
    fileprivate func removing(_ id: UUID) -> Self? {
        switch self {
        case .pane(let pane):
            return pane.id == id ? nil : self
        case .split(let axis, let children):
            let kept = children.compactMap { $0.removing(id) }
            switch kept.count {
            case 0: return nil
            case 1: return kept[0]
            default: return .split(axis, kept)
            }
        }
    }

    /// Lifts a split's children into a parent split along the same axis, so siblings share space equally.
    fileprivate var flattened: Self {
        guard case .split(let axis, let children) = self else { return self }
        return .split(axis, children.flatMap { child -> [Self] in
            let child = child.flattened
            if case .split(axis, let grandchildren) = child { return grandchildren }
            return [child]
        })
    }

    fileprivate func mapPanes(_ transform: (PaneLayout.Pane) -> PaneLayout.Pane) -> Self {
        switch self {
        case .pane(let pane): .pane(transform(pane))
        case .split(let axis, let children): .split(axis, children.map { $0.mapPanes(transform) })
        }
    }
}
