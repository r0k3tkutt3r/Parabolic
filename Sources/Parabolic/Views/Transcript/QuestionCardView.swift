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
            RecordedQuestion(question: card.question, answers: answers, symbol: "checkmark.bubble", label: "Answered")
        case .expired:
            RecordedQuestion(question: card.question, answers: nil, symbol: "clock.badge.xmark", label: "Not answered")
        }
    }
}

private struct RecordedQuestion: View {
    let question: Question
    /// nil when the question lapsed or was skipped.
    let answers: QuestionAnswers?
    let symbol: String
    let label: String
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.chrome) private var chrome

    var body: some View {
        let entries = question.answered(answers ?? [:])
        DecisionRecord(symbol: symbol, label: label, title: title(entries)) {
            ForEach(entries, id: \.id) { entry in
                VStack(alignment: .leading, spacing: 3) {
                    PlainLinkText(entry.header)
                        .font(chrome.caption.weight(.semibold))
                        .foregroundStyle(theme[.textSecondary])
                    PlainLinkText(entry.prompt)
                        .font(type.secondary)
                        .foregroundStyle(theme[.textSecondary])
                    PlainLinkText(entry.answer ?? "No answer")
                        .font(type.secondary.weight(.semibold))
                        .foregroundStyle(theme[entry.answer == nil ? .textTertiary : .textPrimary])
                }
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            }
        }
    }

    /// The answers in the order asked, or what was asked when there are none.
    private func title(_ entries: [Question.Answered]) -> String {
        guard answers != nil else { return entries.map(\.header).joined(separator: ", ") }
        return entries.compactMap { entry in
            entry.answer.map { entries.count == 1 ? $0 : "\(entry.header): \($0)" }
        }.joined(separator: "  ·  ")
    }
}

private struct PendingQuestionCard: View {
    let question: Question
    /// The item whose "Other" was just picked, so its field takes the keyboard once.
    @State private var startedTyping: String?
    @Environment(\.composerDraft) private var draft
    @Environment(\.isFocusedPane) private var isFocusedPane
    @Environment(\.respondToCard) private var respond
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.chrome) private var chrome

    private var given: QuestionDraft { draft?.answers(for: question.id) ?? QuestionDraft() }

    private func update(_ change: (inout QuestionDraft) -> Void) {
        draft?.updateAnswers(for: question.id, change)
    }

    var body: some View {
        DecisionCard {
            DecisionHeader(symbol: "questionmark.bubble.fill",
                           title: question.items.count == 1 ? "Question for you" : "Questions for you",
                           line: "This agent waits for your answer.")
            ForEach(question.items, id: \.id) { item in
                itemView(item)
            }
            Divider().overlay(theme[.divider])
            DecisionActions {
                Button("Skip") { respond.answer(question.id, nil) }
                    .help("Decline to answer")
                Button {
                    respond.answer(question.id, answers)
                } label: {
                    Text("Submit")
                        .foregroundStyle(theme[isComplete ? .onAccent : .textSecondary])
                }
                .buttonStyle(.borderedProminent)
                .tint(theme[.accent])
                .disabled(!isComplete)
            }
        }
    }

    private func itemView(_ item: Question.Item) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PlainLinkText(item.header)
                    .textSelection(.enabled)
                    .font(chrome.caption.weight(.semibold))
                    .foregroundStyle(theme[.textSecondary])
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .overlay(Capsule().strokeBorder(theme[.cardStroke]))
                if item.multiSelect {
                    Text("Choose any")
                        .font(chrome.caption)
                        .foregroundStyle(theme[.textTertiary])
                }
            }
            PlainLinkText(item.prompt)
                .textSelection(.enabled)
                .font(type.body.weight(.semibold))
                .foregroundStyle(theme[.textPrimary])
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 6) {
                ForEach(item.options, id: \.label) { option in
                    OptionRow(label: option.label, detail: option.detail, isMulti: item.multiSelect,
                              isOn: given.picked[item.id]?.contains(option.label) == true) { toggle(option.label, in: item) }
                }
                if item.allowsOther {
                    OptionRow(label: "Other", detail: "", isMulti: item.multiSelect, isOn: given.otherIsOn.contains(item.id)) {
                        toggleOther(in: item)
                    }
                    if given.otherIsOn.contains(item.id) {
                        OtherField(text: Binding(get: { given.otherText[item.id] ?? "" },
                                                 set: { text in update { $0.otherText[item.id] = text } }),
                                   takesFocus: startedTyping == item.id && isFocusedPane,
                                   onFocus: { startedTyping = nil })
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            }
        }
    }

    private func toggle(_ label: String, in item: Question.Item) {
        update { draft in
            var chosen = draft.picked[item.id] ?? []
            if item.multiSelect {
                if !chosen.insert(label).inserted { chosen.remove(label) }
            } else {
                chosen = [label]
                draft.otherIsOn.remove(item.id)
            }
            draft.picked[item.id] = chosen
        }
    }

    private func toggleOther(in item: Question.Item) {
        startedTyping = given.otherIsOn.contains(item.id) ? nil : item.id
        update { draft in
            if draft.otherIsOn.contains(item.id) {
                draft.otherIsOn.remove(item.id)
            } else {
                draft.otherIsOn.insert(item.id)
                if !item.multiSelect { draft.picked[item.id] = [] }
            }
        }
    }

    private func typed(_ item: Question.Item) -> String? {
        guard given.otherIsOn.contains(item.id) else { return nil }
        let text = (given.otherText[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private var isComplete: Bool {
        question.items.allSatisfy { !(given.picked[$0.id] ?? []).isEmpty || typed($0) != nil }
    }

    /// Each question's labels in the order offered, then what the user typed.
    private var answers: QuestionAnswers {
        Dictionary(question.items.map { item in
            let chosen = item.options.map(\.label).filter { given.picked[item.id]?.contains($0) == true }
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
    /// Set when the user has just picked "Other". Appearing alone never takes the keyboard.
    let takesFocus: Bool
    let onFocus: () -> Void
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
            .onChange(of: takesFocus, initial: true) {
                guard takesFocus else { return }
                isFocused = true
                onFocus()
            }
    }
}
