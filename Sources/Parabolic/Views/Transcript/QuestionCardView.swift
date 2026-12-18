import SwiftUI
import ParabolicKit

/// A multiple-choice question the agent asked: a card to answer while it waits, a record line after.
struct QuestionCardView: View {
    let card: QuestionCard

    var body: some View {
        switch card.state {
        case .pending:
            PendingQuestionCard(question: card.question)
        case .answered(let answers):
            CardRecordLine(symbol: "checkmark.bubble", label: "Answered", detail: Self.summary(of: answers, in: card.question))
        case .expired:
            CardRecordLine(symbol: "clock.badge.xmark", label: "Not answered",
                           detail: card.question.items.map(\.header).joined(separator: ", "))
        }
    }

    /// "Header: answer" for each question, in the order asked.
    private static func summary(of answers: QuestionAnswers, in question: Question) -> String {
        question.items.compactMap { item in
            guard let given = answers[item.id], !given.isEmpty else { return nil }
            return question.items.count == 1 ? given.joined(separator: ", ") : "\(item.header): \(given.joined(separator: ", "))"
        }.joined(separator: "  ·  ")
    }
}

private struct PendingQuestionCard: View {
    let question: Question
    @State private var picked: [String: Set<String>] = [:]
    @State private var otherIsOn: Set<String> = []
    @State private var otherText: [String: String] = [:]
    @Environment(\.respondToCard) private var respond
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        let accent = theme[.accent]
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            ForEach(question.items, id: \.id) { item in
                itemView(item)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Skip") { respond.answer(question.id, nil) }
                    .buttonStyle(.bordered)
                    .help("Decline to answer")
                Button("Submit") { respond.answer(question.id, answers) }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    .disabled(!isComplete)
            }
        }
        .padding(14)
        .background(theme[.cardFill], in: shape)
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, style: .continuous)
                .fill(accent)
                .frame(width: 3)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(accent.opacity(0.45)))
        .accessibilityElement(children: .contain)
    }

    private func itemView(_ item: Question.Item) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                IconTile(symbol: "questionmark.bubble.fill", size: 28, tint: .accent)
                Text(item.header)
                    .font(type.caption.weight(.semibold))
                    .foregroundStyle(theme[.accent])
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(theme[.accent].opacity(0.14), in: Capsule())
                if item.multiSelect {
                    Text("Choose any")
                        .font(type.caption)
                        .foregroundStyle(theme[.textTertiary])
                }
            }
            Text(item.prompt)
                .font(type.body.weight(.semibold))
                .foregroundStyle(theme[.textPrimary])
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 6) {
                ForEach(item.options, id: \.label) { option in
                    OptionRow(label: option.label, detail: option.detail, isMulti: item.multiSelect,
                              isOn: picked[item.id]?.contains(option.label) == true) { toggle(option.label, in: item) }
                }
                if item.allowsOther {
                    OptionRow(label: "Other", detail: "", isMulti: item.multiSelect, isOn: otherIsOn.contains(item.id)) {
                        toggleOther(in: item)
                    }
                    if otherIsOn.contains(item.id) {
                        OtherField(text: Binding(get: { otherText[item.id] ?? "" }, set: { otherText[item.id] = $0 }))
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
        }
    }

    private func toggle(_ label: String, in item: Question.Item) {
        var chosen = picked[item.id] ?? []
        if item.multiSelect {
            if !chosen.insert(label).inserted { chosen.remove(label) }
        } else {
            chosen = [label]
            otherIsOn.remove(item.id)
        }
        picked[item.id] = chosen
    }

    private func toggleOther(in item: Question.Item) {
        if otherIsOn.contains(item.id) {
            otherIsOn.remove(item.id)
        } else {
            otherIsOn.insert(item.id)
            if !item.multiSelect { picked[item.id] = [] }
        }
    }

    private func typed(_ item: Question.Item) -> String? {
        guard otherIsOn.contains(item.id) else { return nil }
        let text = (otherText[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private var isComplete: Bool {
        question.items.allSatisfy { !(picked[$0.id] ?? []).isEmpty || typed($0) != nil }
    }

    /// Each question's labels in the order offered, then what the user typed.
    private var answers: QuestionAnswers {
        Dictionary(question.items.map { item in
            let chosen = item.options.map(\.label).filter { picked[item.id]?.contains($0) == true }
            return (item.id, chosen + (typed(item).map { [$0] } ?? []))
        }, uniquingKeysWith: { _, later in later })
    }
}

private struct OptionRow: View {
    let label: String
    let detail: String
    let isMulti: Bool
    let isOn: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(theme[isOn ? .accent : .textTertiary])
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(type.secondary.weight(.medium))
                        .foregroundStyle(theme[.textPrimary])
                    if !detail.isEmpty {
                        Text(detail)
                            .font(type.caption)
                            .foregroundStyle(theme[.textSecondary])
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme[isOn ? .accent : .userBubble].opacity(isOn ? 0.12 : hovering ? 0.7 : 0), in: shape)
            .overlay(shape.strokeBorder(isOn ? theme[.accent].opacity(0.6) : theme[.cardStroke]))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(motion.spring, value: isOn)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var symbol: String {
        switch (isMulti, isOn) {
        case (false, false): "circle"
        case (false, true): "circle.inset.filled"
        case (true, false): "square"
        case (true, true): "checkmark.square.fill"
        }
    }
}

private struct OtherField: View {
    @Binding var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        TextField("Type your answer", text: $text)
            .textFieldStyle(.plain)
            .font(type.secondary)
            .foregroundStyle(theme[.textPrimary])
            .focused($isFocused)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme[.accent].opacity(0.5)))
            .padding(.leading, 26)
            .onAppear { isFocused = true }
    }
}
