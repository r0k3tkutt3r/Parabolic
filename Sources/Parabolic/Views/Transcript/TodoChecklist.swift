import SwiftUI
import ParabolicKit

/// The agent's own checklist, pinned above the message box while it has work left.
struct TodoChecklist: View {
    let todos: [TodoItem]
    /// nil until the user chooses: open where the pane has room for it.
    @State private var chosenExpanded: Bool?
    @Environment(\.paneHeight) private var paneHeight
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    private var isExpanded: Bool { chosenExpanded ?? (paneHeight >= 420) }
    private var done: Int { todos.count { $0.status == .completed } }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(motion.ease) { chosenExpanded = !isExpanded }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checklist")
                        .foregroundStyle(theme[.accent])
                    Text("\(done) of \(todos.count) done")
                        .font(type.secondary.weight(.semibold))
                        .foregroundStyle(theme[.textPrimary])
                        .monospacedDigit()
                    ProgressView(value: Double(done), total: Double(max(todos.count, 1)))
                        .progressViewStyle(.linear)
                        .tint(theme[.accent])
                        .frame(maxWidth: 80)
                    Spacer(minLength: 0)
                    DisclosureChevron(isExpanded: isExpanded)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Hides the list" : "Shows the list")
            if isExpanded {
                Rectangle().fill(theme[.cardStroke]).frame(height: 1)
                list
                    .transition(.opacity)
            }
        }
        // Opaque, as the transcript scrolls under it; the hairline alone marks its edge.
        .background(theme[.surface], in: shape)
        .overlay(shape.strokeBorder(theme[.cardStroke]))
        .clipShape(shape)
        .padding(.top, 6)
        .composerColumn()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Checklist")
    }

    private var list: some View {
        let rows = VStack(alignment: .leading, spacing: 2) {
            ForEach(todos) { item in
                TodoRow(item: item)
            }
        }
        .padding(6)
        // In a short pane the list gets what the message box leaves, down to a row or two.
        let height = min(180, max(40, paneHeight - 260))
        return ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }
        }
        .frame(maxHeight: height)
    }
}

private struct TodoRow: View {
    let item: TodoItem
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(theme[color])
                .frame(width: 16)
            Text(item.title)
                .font(type.secondary.weight(item.status == .inProgress ? .semibold : .regular))
                .strikethrough(item.status == .completed)
                .foregroundStyle(theme[item.status == .completed ? .textTertiary : item.status == .inProgress ? .textPrimary : .textSecondary])
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(theme[.accent].opacity(item.status == .inProgress ? 0.12 : 0),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.status == .completed ? "Done" : item.status == .inProgress ? "In progress" : "To do")
    }

    private var symbol: String {
        switch item.status {
        case .pending: "circle"
        case .inProgress: "circle.dotted.circle"
        case .completed: "checkmark.circle.fill"
        }
    }

    private var color: ColorToken {
        switch item.status {
        case .pending: .textTertiary
        case .inProgress: .accent
        case .completed: .statusFinished
        }
    }
}
