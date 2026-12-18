import SwiftUI
import ParabolicKit

/// The agent's own checklist, pinned above the message box while it has work left.
struct TodoChecklist: View {
    let todos: [TodoItem]
    @State private var isExpanded = true
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    private var done: Int { todos.count { $0.status == .completed } }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(motion.spring) { isExpanded.toggle() }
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
        .background(theme[.cardFill], in: shape)
        .overlay(shape.strokeBorder(theme[.cardStroke]))
        .clipShape(shape)
        .padding(.horizontal, Layout.columnPadding - 8)
        .padding(.top, 6)
        .frame(maxWidth: Layout.columnWidth)
        .frame(maxWidth: .infinity)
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
        return ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }.frame(maxHeight: 180)
        }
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
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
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
