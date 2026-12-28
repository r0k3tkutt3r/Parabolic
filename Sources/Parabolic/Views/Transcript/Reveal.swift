import SwiftUI

/// What a row is being asked to show: a call inside it, or the row itself.
struct RevealTarget: Equatable {
    let target: String
    /// New for each request, so something closed again since opens again.
    let request: Int
    /// Find marks where it is; a row that's only brought into view isn't marked.
    var isMarked = false

    /// Find's requests open cards too. Another request only opens the group a row is folded in, so a
    /// card answered after being revealed still closes to its one line.
    var matchRequest: Int? { isMarked ? request : nil }

    /// Names the marked view, for scrolling to it inside a tall row.
    var scrollID: String { "revealed-\(target)" }
}

extension EnvironmentValues {
    /// Set inside the one row being shown.
    @Entry var revealed: RevealTarget?
}

extension View {
    /// Opens a disclosure that holds what's being shown, once per request, so it can be closed again.
    /// While it's open, its row stays drawn.
    func opensWhenRevealed(_ request: Int?, _ isExpanded: Binding<Bool>) -> some View {
        onChange(of: request, initial: true) { if request != nil { isExpanded.wrappedValue = true } }
            .modifier(KeepsRowDrawn(isExpanded: isExpanded.wrappedValue))
    }

    /// The plate under Find's current match. It's filled and outlined, so it shows without color.
    func findMark(_ target: RevealTarget?) -> some View {
        modifier(FindMark(target: target))
    }
}

private struct FindMark: ViewModifier {
    let target: RevealTarget?
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.background {
            if let target {
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                shape.fill(target.isMarked ? theme[.selection] : .clear)
                    .overlay { if target.isMarked { shape.strokeBorder(theme[.accent], lineWidth: 2) } }
                    .padding(-6)
                    .id(target.scrollID)
                    .accessibilityHidden(true)
            }
        }
    }
}
