import SwiftUI
import ParabolicKit

/// A strip offering to turn notifications on, the first time an agent is working and macOS hasn't
/// been asked. Takes no room otherwise.
struct NotificationPrompt: View {
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @AppStorage("notificationPromptDismissed") private var dismissed = false
    @State private var offer = NotificationOffer()
    private let permission = NotificationPermission.shared

    var body: some View {
        // Always present, so the tasks that decide whether to show the strip run while it's hidden.
        VStack(spacing: 0) {
            if offer.isShowing { strip } else { Color.clear.frame(height: 0) }
        }
        .task { await permission.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await permission.refresh() }
        }
        .onChange(of: store.hasWorkingAgent, initial: true) { update() }
        .onChange(of: permission.access) { update() }
        .onChange(of: dismissed) { update() }
    }

    private var strip: some View {
        HStack(spacing: 10) {
            Image(systemName: "bell.badge")
                .foregroundStyle(theme[.accent])
                .accessibilityHidden(true)
            Text("Get notified when an agent finishes or needs you while you're in another app.")
                .font(chrome.status)
                .foregroundStyle(theme[.textPrimary])
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Turn On Notifications") { Task { await permission.request() } }
            Button("Dismiss", systemImage: "xmark") { dismissed = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(theme[.textSecondary])
                .help("Don't offer this again. Settings can still turn notifications on.")
        }
        .font(chrome.status)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(theme[.cardFill])
        .overlay(alignment: .bottom) { Rectangle().fill(theme[.divider]).frame(height: 1) }
    }

    private func update() {
        offer.update(access: permission.access, working: store.hasWorkingAgent, dismissed: dismissed)
    }
}
