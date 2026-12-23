import SwiftUI
import AppKit
import ParabolicKit

struct NotificationSettings: View {
    @Environment(AppSettings.self) private var settings
    private let permission = NotificationPermission.shared

    var body: some View {
        @Bindable var settings = settings
        SettingsScroll {
            SettingGroup("macOS") {
                SettingRow(.notificationAccess, accessExplanation) { _ in
                    if permission.access == .undetermined {
                        Button("Turn On Notifications") { Task { await permission.request() } }
                    } else {
                        Button("Open System Settings", action: NotificationPermission.openSystemSettings)
                    }
                }
            }
            SettingGroup("Notify me") {
                SettingRow(.notifyFinished) { toggle($0, .finished) }
                SettingRow(.notifyFailed) { toggle($0, .failed) }
                SettingRow(.notifyApproval) { toggle($0, .approval) }
                SettingRow(.notificationSound) { Toggle($0, isOn: $settings.notificationSound) }
            }
        }
        .task { await permission.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await permission.refresh() }
        }
    }

    private var accessExplanation: String {
        switch permission.access {
        case .undetermined:
            "Notifications aren't on yet. macOS asks you once. Parabolic can then tell you when an agent finishes or needs you while you're in another app."
        case .denied:
            "Notifications are turned off for Parabolic in System Settings."
        case .allowed, nil:
            "Notifications only appear while Parabolic isn't the frontmost app. One per agent: a newer one replaces the last."
        }
    }

    private func toggle(_ title: String, _ kind: AgentAlert.Kind) -> some View {
        Toggle(title, isOn: Binding(
            get: { settings.notifyOn.contains(kind) },
            set: { on in
                if on { settings.notifyOn.insert(kind) } else { settings.notifyOn.remove(kind) }
            }))
    }
}
