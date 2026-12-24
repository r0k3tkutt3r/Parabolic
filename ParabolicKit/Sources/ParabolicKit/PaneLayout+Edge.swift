import CoreGraphics
import Foundation

extension PaneLayout {
    /// The edge a pane comes and goes by, y growing downward: its side of its own split. nil for a lone pane.
    public func edge(of id: UUID) -> CGRectEdge? { root.edge(of: id) }
}

extension PaneLayout.Node {
    fileprivate func edge(of id: UUID) -> CGRectEdge? {
        guard case .split(let axis, let children, _) = self else { return nil }
        for (index, child) in children.enumerated() {
            guard case .pane(let pane) = child else {
                if let edge = child.edge(of: id) { return edge }
                continue
            }
            if pane.id == id {
                return index == 0 ? (axis == .row ? .minXEdge : .minYEdge) : (axis == .row ? .maxXEdge : .maxYEdge)
            }
        }
        return nil
    }
}
