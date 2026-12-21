import SwiftUI
import AppKit
import ParabolicKit

/// Find in the pane's transcript: the text, which match of how many, and the way to the others.
struct FindBar: View {
    @Bindable var find: TranscriptFind
    let close: () -> Void
    @FocusState private var isFocused: Bool
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(theme[.textSecondary])
                .accessibilityHidden(true)
            TextField("Find in this chat", text: $find.query)
                .textFieldStyle(.plain)
                .foregroundStyle(theme[.textPrimary])
                .focused($isFocused)
                .onSubmit {
                    if NSEvent.modifierFlags.contains(.shift) { find.previous() } else { find.next() }
                    isFocused = true
                }
            Text(find.summary)
                .monospacedDigit()
                .foregroundStyle(theme[.textSecondary])
                .fixedSize()
            button("chevron.up", "Previous match") { find.previous() }
                .disabled(find.matches.isEmpty)
            button("chevron.down", "Next match") { find.next() }
                .disabled(find.matches.isEmpty)
            button("xmark", "Close Find", action: close)
        }
        .font(chrome.status)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(theme[.surface])
        .overlay(alignment: .bottom) { Rectangle().fill(theme[.divider]).frame(height: 1) }
        .onExitCommand(perform: close)
        .onChange(of: find.focusRequests, initial: true) {
            // Later: a field that has only just appeared can't take the keyboard yet.
            if find.claimFocusRequest() { Task { isFocused = true } }
        }
        .onChange(of: find.summary == "No results") { _, isEmpty in
            if isEmpty { AccessibilityNotification.Announcement("No results").post() }
        }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .foregroundStyle(theme[.textSecondary])
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
