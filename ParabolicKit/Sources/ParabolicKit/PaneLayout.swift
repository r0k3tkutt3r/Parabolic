import CoreGraphics
import Foundation

/// The window's panes: a tree of row and column splits whose leaves are panes, one of them focused.
/// Splitting along the axis a pane already sits in adds a sibling, so three panes in a row share
/// the width equally instead of nesting halves.
public struct PaneLayout: Codable, Equatable, Sendable {
    public static let maxPanes = 8
    /// The least room a pane is useful in: its header, a few lines of transcript, the message box and
    /// its controls with the permission scope in words.
    public static let minPaneSize = CGSize(width: 270, height: 220)
    /// Between panes, and around them when there are several.
    public static let gap: CGFloat = 6
    public static let minSidePanelWidth: CGFloat = 280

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
        /// The uncommitted git changes in a folder.
        case diff(folder: URL)
        /// An agent's browser. Hidden, with no pane, until the user shows it.
        case browser(AgentID)
        /// A shell in an agent's folder.
        case terminal(AgentID)

        /// The agent that has to exist for this to be shown.
        var agent: AgentID? {
            switch self {
            case .agent(let id), .browser(let id), .terminal(let id): id
            case .newChat, .diff: nil
            }
        }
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

    /// Panes in the tree's order.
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

    /// Shows content on an agent's behalf: in the pane that already has it, else in a new one. Focus
    /// stays where the user left it. Returns why there's no new pane, or nil when the content is shown.
    /// `size` is the grid's, nil when unknown.
    @discardableResult
    public mutating func open(_ content: Content, beside agent: AgentID, in size: CGSize? = nil) -> Refusal? {
        if shows(content) { return nil }
        guard canSplit else { return .paneLimit }
        // The roomiest pane gives up half, the agent's own among equals.
        let own = panes.first { $0.agent == agent }?.id ?? focusedID
        let frames = root.frames(in: CGRect(x: 0, y: 0, width: 10_000, height: 10_000), stacking: false)
        let order = panes.map(\.id).enumerated().sorted { a, b in
            func rank(_ pane: (offset: Int, element: UUID)) -> (CGFloat, Int, Int) {
                let frame = frames[pane.element] ?? .zero
                return ((frame.width * frame.height / 1000).rounded(), pane.element == own ? 1 : 0, -pane.offset)
            }
            return rank(a) > rank(b)
        }.map(\.element)
        // Beside a lone pane, except a terminal, which needs the width.
        var axes: [Axis] = [.column, .row]
        if case .terminal = content {} else if panes.count == 1 { axes = [.row, .column] }
        for id in order {
            for axis in axes {
                let opened = root.inserting(Pane(content: content), after: id, along: axis)
                if fits(opened, in: size) {
                    root = opened
                    return nil
                }
            }
        }
        return .noRoom
    }

    public func shows(_ content: Content) -> Bool { panes.contains { $0.content == content } }

    /// Shows content for an agent in a new pane, if there's room, or hides it. A lone pane showing
    /// it goes back to the agent.
    public mutating func toggle(_ content: Content, beside agent: AgentID, in size: CGSize? = nil) {
        if let shown = panes.first(where: { $0.content == content }) {
            if panes.count == 1 { set(.agent(agent), in: shown.id) } else { close(shown.id) }
        } else {
            open(content, beside: agent, in: size)
        }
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

    /// Focuses the pane showing the content, if there is one.
    public mutating func focus(_ content: Content) {
        if let pane = panes.first(where: { $0.content == content }) { focusedID = pane.id }
    }

    /// Focuses the nth pane in reading order, counting from zero, as a grid of `size` shows them.
    public mutating func focus(index: Int, in size: CGSize? = nil) {
        let order = numbered(in: size)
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

    /// Panes that need an agent that no longer exists become new chats.
    public mutating func keepAgents(_ exists: (AgentID) -> Bool) {
        root = root.mapPanes { pane in
            guard let agent = pane.content.agent, !exists(agent) else { return pane }
            var emptied = pane
            emptied.content = .newChat(folder: nil)
            return emptied
        }
    }
}

// MARK: Fitting the window

extension PaneLayout {
    /// Why there's no new pane.
    public enum Refusal: Equatable, Sendable { case paneLimit, noRoom }

    /// What the saved arrangement takes with every pane at its minimum.
    public var minimumSize: CGSize { root.minimumSize }

    /// Where each pane goes in a grid of `size`: as saved when every pane gets its minimum. Otherwise
    /// side-by-side splits that don't fit are stacked, and if that's too tall, the panes are regrouped
    /// into columns in reading order. The saved layout is never changed, so more room brings it back.
    public func frames(in size: CGSize) -> [UUID: CGRect] {
        let bounds = CGRect(origin: .zero, size: size)
        var best = root.frames(in: bounds, stacking: false)
        var bestFit = Self.fit(best)
        let ids = panes.map(\.id)
        let others = [root.frames(in: bounds, stacking: true)]
            + (1...ids.count).reversed().map { Self.columns(ids, count: $0, in: bounds) }
        for candidate in others where bestFit < 1 {
            let fit = Self.fit(candidate)
            if fit > bestFit { (best, bestFit) = (candidate, fit) }
        }
        return best
    }

    /// The panes as they read on screen, top to bottom and then left to right; ⌘1 is the first. nil
    /// size is the saved arrangement.
    public func numbered(in size: CGSize?) -> [Pane] {
        let frames = frames(in: size ?? CGSize(width: 10_000, height: 10_000))
        // Rounded, so tops that differ by a rounding error count as level.
        func place(_ pane: Pane) -> (CGFloat, CGFloat) { frames[pane.id].map { ($0.minY.rounded(), $0.minX) } ?? (0, 0) }
        return panes.sorted { place($0) < place($1) }
    }

    /// Why the focused pane can't be split that way in a grid of `size`, or nil if it can. The result has
    /// to fit as asked: a split to the right that would only fit stacked is refused. nil size is unknown.
    public func splitRefusal(_ axis: Axis, in size: CGSize?) -> Refusal? {
        guard canSplit else { return .paneLimit }
        var split = self
        split.split(axis, content: .newChat(folder: nil))
        return fits(split.root, in: size) ? nil : .noRoom
    }

    /// Whether `root` fits the grid, `size` being what it is with the panes as they are now.
    private func fits(_ root: Node, in size: CGSize?) -> Bool {
        guard let size else { return true }
        // A lone pane's grid has no padding around it yet.
        let padding = panes.count == 1 ? 2 * Self.gap : 0
        let needed = root.minimumSize
        return needed.width <= size.width - padding && needed.height <= size.height - padding
    }

    /// Whether the side panel gives up its place so side-by-side panes keep their width. `detailWidth`
    /// is the panes and the panel together. A few points of play stop it flickering at the boundary.
    public func hidesSidePanel(detailWidth: CGFloat, isHidden: Bool) -> Bool {
        let padding = panes.count > 1 ? 2 * Self.gap : 0
        let needed = minimumSize.width + padding + Self.minSidePanelWidth
        return detailWidth < (isHidden ? needed : needed - 8)
    }

    /// 1 when every pane has its minimum, less by how far the tightest one falls short.
    private static func fit(_ frames: [UUID: CGRect]) -> CGFloat {
        frames.values.map { min($0.width / minPaneSize.width, $0.height / minPaneSize.height, 1) }.min() ?? 1
    }

    /// The panes in `count` columns, filled in order, the later columns taking any extra.
    private static func columns(_ ids: [UUID], count: Int, in bounds: CGRect) -> [UUID: CGRect] {
        var frames: [UUID: CGRect] = [:]
        var rest = ids[...]
        for (index, column) in bounds.divided(along: .row, into: count).enumerated() {
            let taken = rest.prefix(rest.count / (count - index))
            rest = rest.dropFirst(taken.count)
            for (id, frame) in zip(taken, column.divided(along: .column, into: taken.count)) { frames[id] = frame }
        }
        return frames
    }
}

extension CGRect {
    /// Equal parts side by side or stacked, a gap between each.
    fileprivate func divided(along axis: PaneLayout.Axis, into count: Int) -> [CGRect] {
        let gaps = PaneLayout.gap * CGFloat(count - 1)
        let part = ((axis == .row ? width : height) - gaps) / CGFloat(count)
        return (0..<count).map { index in
            let offset = CGFloat(index) * (part + PaneLayout.gap)
            return axis == .row ? CGRect(x: minX + offset, y: minY, width: part, height: height)
                                : CGRect(x: minX, y: minY + offset, width: width, height: part)
        }
    }
}

extension PaneLayout.Node {
    /// Children share a split equally, so each needs as much as the neediest.
    fileprivate var minimumSize: CGSize {
        guard case .split(let axis, let children) = self else { return PaneLayout.minPaneSize }
        let sizes = children.map(\.minimumSize)
        let width = sizes.map(\.width).max() ?? 0, height = sizes.map(\.height).max() ?? 0
        let count = CGFloat(children.count), gaps = PaneLayout.gap * (count - 1)
        return axis == .row ? CGSize(width: width * count + gaps, height: height)
                            : CGSize(width: width, height: height * count + gaps)
    }

    /// With `stacking`, a row split too narrow for its children is stacked instead.
    fileprivate func frames(in rect: CGRect, stacking: Bool) -> [UUID: CGRect] {
        switch self {
        case .pane(let pane):
            return [pane.id: rect]
        case .split(let own, let children):
            let axis: PaneLayout.Axis = stacking && rect.width < minimumSize.width ? .column : own
            return zip(children, rect.divided(along: axis, into: children.count)).reduce(into: [:]) { frames, child in
                frames.merge(child.0.frames(in: child.1, stacking: stacking)) { $1 }
            }
        }
    }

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
