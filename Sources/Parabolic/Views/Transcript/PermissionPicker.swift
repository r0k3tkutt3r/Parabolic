import SwiftUI
import ParabolicKit

/// Who answers the agent's permission requests, and the switch for it.
struct PermissionChoice {
    let harness: HarnessKind
    let current: PermissionMode
    /// The harness can't switch until its running turn ends.
    var isLocked = false
    let set: (PermissionMode) -> Void
}

/// The composer's permissions button and the popover it opens.
struct PermissionPickerButton: View {
    let choice: PermissionChoice
    @State private var isPresented = false
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.isFocusedPane) private var isFocusedPane

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: choice.current.symbol)
                    .font(.system(size: 10, weight: .semibold))
                Text(choice.harness.label(for: choice.current))
                    .font(type.caption.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(theme[choice.current == .default ? .textSecondary : .accent])
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(theme[.userBubble].opacity(isPresented ? 1 : 0), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(isFocusedPane ? KeyboardShortcut("m", modifiers: [.command, .shift]) : nil)
        .disabled(choice.isLocked)
        .help(choice.isLocked ? "Change permissions once this turn ends" : "\(choice.current.explanation) (⇧⌘M)")
        .accessibilityLabel("Permissions: \(choice.harness.label(for: choice.current))")
        .popover(isPresented: $isPresented, arrowEdge: .top) {
            PermissionPicker(choice: choice) { isPresented = false }
        }
    }
}

private struct PermissionPicker: View {
    let choice: PermissionChoice
    let dismiss: () -> Void
    @FocusState private var hasFocus: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("Permissions")
            ForEach(Array(choice.harness.permissionModes.enumerated()), id: \.element) { index, mode in
                PickerRow(shortcut: index + 1, action: { choice.set(mode); dismiss() }) {
                    HStack(spacing: 10) {
                        Image(systemName: mode.symbol).frame(width: 18).foregroundStyle(theme[.textSecondary])
                        VStack(alignment: .leading, spacing: 1) {
                            Text(choice.harness.label(for: mode))
                            Text(mode.explanation).font(.caption).foregroundStyle(theme[.textTertiary])
                        }
                    }
                } trailing: {
                    if mode == choice.current {
                        Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(theme[.accent])
                    } else {
                        Text("\(index + 1)").monospacedDigit().foregroundStyle(theme[.textTertiary])
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .frame(width: 360)
        // Without focus the popover never becomes key, so the number keys type into the composer.
        .focusable()
        .focusEffectDisabled()
        .focused($hasFocus)
        .onAppear { hasFocus = true }
    }
}

extension PermissionMode {
    var symbol: String {
        switch self {
        case .default: "hand.raised"
        case .acceptEdits: "pencil"
        case .plan: "list.bullet.clipboard"
        case .auto: "checkmark.shield"
        }
    }

    var explanation: String {
        switch self {
        case .default: "You approve commands and edits before they run"
        case .acceptEdits: "Edits go ahead; you approve commands"
        case .plan: "The agent plans first, then asks you to approve the plan"
        case .auto: "An automatic reviewer judges each action's risk"
        }
    }
}
