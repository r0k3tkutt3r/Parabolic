import SwiftUI
import ParabolicKit

/// The agent's model, effort and fast mode, and what it may switch to. Changes apply from the
/// next message, which resumes the same conversation.
struct ModelChoice {
    var current: String
    var effort: String?
    var fastMode: Bool
    var fastStatus: FastModeStatus?
    var options: [ModelOption]
    var setModel: (String) -> Void
    var setEffort: (String?) -> Void
    var setFastMode: (Bool) -> Void

    var currentOption: ModelOption? { options.first { $0.id == current } }
    var main: [ModelOption] { options.filter { !$0.isOverflow } }
    var more: [ModelOption] { options.filter(\.isOverflow) }

    var name: String { currentOption?.displayName ?? current }

    /// "Opus 5.5 · High": what the composer's button reads where it fits, and the name alone where it doesn't.
    var summary: String {
        effort.map { "\(name) · \(EffortLevel.label($0))" } ?? name
    }
}

enum EffortLevel {
    static func label(_ raw: String) -> String {
        switch raw {
        case "xhigh": "Extra high"
        default: raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }
}

/// The composer's model button and the popover it opens.
struct ModelPickerButton: View {
    let choice: ModelChoice
    let isDisabled: Bool
    @Binding var isPresented: Bool
    @State private var isHovered = false
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion
    @Environment(\.isFocusedPane) private var isFocusedPane

    private static let anchorWidth: CGFloat = 56

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            ComposerControlLabel(isHighlighted: isPresented || isHovered) {
                if choice.fastMode {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(theme[.approvalTint])
                        .accessibilityLabel("Fast mode")
                }
                ViewThatFits(in: .horizontal) {
                    Text(choice.summary)
                    Text(choice.name).minimumScaleFactor(ComposerControl.minimumScale)
                }
                .lineLimit(1)
                ComposerDisclosure()
            }
        }
        .onHover { isHovered = $0 }
        .animation(motion.ease, value: isHovered)
        .accessibilityLabel("Model: \(choice.summary)\(choice.fastMode ? ", fast mode" : "")")
        .buttonStyle(.plain)
        .keyboardShortcut(isFocusedPane ? KeyboardShortcut("i", modifiers: .command) : nil)
        .disabled(isDisabled)
        .help(isDisabled ? "\(choice.summary). Change the model once this turn ends" : "\(choice.summary). Model, effort and fast mode (⌘I)")
        // Anchored to a fixed strip at the leading edge: the label widens as the effort changes,
        // and a popover on the whole button would slide with its center.
        .background(alignment: .leading) {
            Color.clear
                .frame(width: Self.anchorWidth)
                .popover(isPresented: $isPresented, arrowEdge: .top) {
                    ModelPicker(choice: choice) { isPresented = false }
                }
        }
    }
}

private struct ModelPicker: View {
    let choice: ModelChoice
    let dismiss: () -> Void

    private enum Page { case main, effort, more }
    @State private var page = Page.main
    @FocusState private var hasFocus: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        Group {
            switch page {
            case .main: mainPage
            case .effort: effortPage
            case .more: morePage
            }
        }
        .padding(.vertical, 8)
        .frame(width: 320)
        // Without focus the popover never becomes key, so plain number keys type into the composer.
        .focusable()
        .focusEffectDisabled()
        .focused($hasFocus)
        .onAppear { hasFocus = true }
        .onKeyPress(.leftArrow) { stepEffort(-1) }
        .onKeyPress(.rightArrow) { stepEffort(1) }
    }

    /// Left and right step the effort from the main and Effort pages, without opening the Effort page.
    private func stepEffort(_ delta: Int) -> KeyPress.Result {
        guard page != .more, let option = choice.currentOption, !option.efforts.isEmpty else { return .ignored }
        choice.setEffort(option.effort(steppingFrom: choice.effort, by: delta))
        return .handled
    }

    private var mainPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("Model")
            ForEach(Array(choice.main.enumerated()), id: \.element.id) { index, option in
                PickerRow(shortcut: index < 9 ? index + 1 : nil, action: { pick(option) }) {
                    ModelLabel(option: option)
                } trailing: {
                    if option.id == choice.current {
                        Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(theme[.accent])
                    } else if index < 9 {
                        Text("\(index + 1)").monospacedDigit().foregroundStyle(theme[.textTertiary])
                    }
                }
            }
            if let efforts = choice.currentOption?.efforts, !efforts.isEmpty {
                PickerDivider()
                PickerRow(action: { page = .effort }) {
                    Text("Effort")
                } trailing: {
                    Text("← →").font(.caption).foregroundStyle(theme[.textTertiary])
                    Text(choice.effort.map(EffortLevel.label) ?? "Default").foregroundStyle(theme[.textSecondary])
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(theme[.textTertiary])
                }
            }
            if !choice.more.isEmpty {
                PickerDivider()
                PickerRow(action: { page = .more }) {
                    Text("More models")
                } trailing: {
                    if let current = choice.currentOption, current.isOverflow {
                        Text(current.displayName).foregroundStyle(theme[.textSecondary])
                    }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(theme[.textTertiary])
                }
            }
            if choice.currentOption?.supportsFastMode == true {
                PickerDivider()
                SectionTitle("Fast mode")
                HStack {
                    Text("Enable fast mode").foregroundStyle(theme[.textPrimary])
                    Spacer(minLength: 8)
                    Toggle("Enable fast mode", isOn: Binding(get: { choice.fastMode }, set: { choice.setFastMode($0) }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                if let note = fastNote {
                    Text(note.text)
                        .font(.caption)
                        .foregroundStyle(theme[note.isWarning ? .approvalTint : .textSecondary])
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 4)
                }
            }
        }
    }

    private var effortPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            BackRow(title: "Effort") { page = .main }
            PickerRow(shortcut: 0, action: { choice.setEffort(nil); page = .main }) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Default")
                    if let fallback = choice.currentOption?.defaultEffort {
                        Text("The model's own, \(EffortLevel.label(fallback).lowercased())")
                            .font(.caption).foregroundStyle(theme[.textTertiary])
                    }
                }
            } trailing: {
                if choice.effort == nil { checkmark } else { shortcutHint(0) }
            }
            ForEach(Array((choice.currentOption?.efforts ?? []).enumerated()), id: \.element) { index, level in
                let shortcut = index < 9 ? index + 1 : nil
                PickerRow(shortcut: shortcut, action: { choice.setEffort(level); page = .main }) {
                    Text(EffortLevel.label(level))
                } trailing: {
                    if choice.effort == level { checkmark } else if let shortcut { shortcutHint(shortcut) }
                }
            }
        }
    }

    private var morePage: some View {
        VStack(alignment: .leading, spacing: 0) {
            BackRow(title: "More models") { page = .main }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(choice.more) { option in
                        PickerRow(action: { pick(option) }) {
                            ModelLabel(option: option, showsDetail: true)
                        } trailing: {
                            if option.id == choice.current { checkmark }
                        }
                    }
                }
            }
            .frame(maxHeight: 320)
        }
    }

    private func shortcutHint(_ key: Int) -> some View {
        Text("\(key)").monospacedDigit().foregroundStyle(theme[.textTertiary])
    }

    private var checkmark: some View {
        Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(theme[.accent])
    }

    private var fastNote: (text: String, isWarning: Bool)? {
        if let reason = choice.fastStatus?.unavailableReason { return (reason, true) }
        if choice.fastMode && choice.fastStatus == nil { return ("Applies from your next message.", false) }
        return nil
    }

    /// A model the new choice can't run at the old effort falls back to its own default.
    private func pick(_ option: ModelOption) {
        choice.setModel(option.id)
        if let effort = choice.effort, !option.efforts.contains(effort) { choice.setEffort(nil) }
        if choice.fastMode && !option.supportsFastMode { choice.setFastMode(false) }
        dismiss()
    }
}

private struct ModelLabel: View {
    let option: ModelOption
    var showsDetail = false
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                Text(option.displayName)
                if option.isDefault {
                    Label("Default", systemImage: "info.circle")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(theme[.textSecondary])
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(theme[.inlineCode], in: Capsule())
                        .help(option.detail ?? "")
                }
            }
            if showsDetail, let detail = option.detail {
                Text(detail).font(.caption).foregroundStyle(theme[.textTertiary]).lineLimit(1)
            }
        }
        .help(option.detail ?? "")
    }
}

struct SectionTitle: View {
    let title: String
    @Environment(\.theme) private var theme
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.callout)
            .foregroundStyle(theme[.textTertiary])
            .padding(.horizontal, 14)
            .padding(.top, 4)
            .padding(.bottom, 4)
    }
}

private struct PickerDivider: View {
    @Environment(\.theme) private var theme
    var body: some View {
        Rectangle().fill(theme[.divider]).frame(height: 1).padding(.horizontal, 14).padding(.vertical, 6)
    }
}

private struct BackRow: View {
    let title: String
    let back: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: back) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left").font(.caption.weight(.semibold))
                Text(title).font(.callout)
            }
            .foregroundStyle(theme[.textTertiary])
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
    }
}

/// One full-width row: a hover highlight, an optional number key, and trailing detail.
struct PickerRow<Label: View, Trailing: View>: View {
    var shortcut: Int?
    let action: () -> Void
    @ViewBuilder var label: Label
    @ViewBuilder var trailing: Trailing
    @State private var hovering = false
    @Environment(\.theme) private var theme

    var body: some View {
        let button = Button(action: action) {
            HStack(spacing: 8) {
                label.foregroundStyle(theme[.textPrimary])
                Spacer(minLength: 8)
                trailing
            }
            .font(.body)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(theme[.userBubble].opacity(hovering ? 1 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
            .padding(.horizontal, 4)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        if let shortcut {
            button.keyboardShortcut(KeyEquivalent(Character("\(shortcut)")), modifiers: [])
        } else {
            button
        }
    }
}
