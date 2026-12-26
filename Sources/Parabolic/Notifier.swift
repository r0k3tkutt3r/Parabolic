import Accessibility
import AppKit
import UserNotifications
import ParabolicKit

/// Posts a macOS notification when an agent needs you and Parabolic isn't frontmost, and
/// brings that agent's pane forward when it is clicked.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    private let store: AgentStore
    private let settings: AppSettings
    private let center = UNUserNotificationCenter.current()
    var openMainWindow: (() -> Void)?

    static let mainWindowID = "main"

    /// The windows that have shown the panes, which tells them from Settings.
    private let mainWindows = NSHashTable<NSWindow>.weakObjects()

    func adopt(mainWindow window: NSWindow) { mainWindows.add(window) }
    func isMain(_ window: NSWindow?) -> Bool { mainWindows.contains(window) }

    init(store: AgentStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
        super.init()
        center.delegate = self
        store.onAlert = { [weak self] in self?.post($0) }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.clearFocusedAgent() }
        }
        watchFocus()
    }

    private func post(_ alert: AgentAlert) {
        if NSApp.isActive {
            // Agent alerts arrive on requests and turn endings, independent of transcript updates.
            AccessibilityNotification.Announcement("\(alert.title). \(alert.body)").post()
            return
        }
        guard settings.notifyOn.contains(alert.kind) else { return }
        let id = alert.agentID.raw.uuidString
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.subtitle = alert.folder
        content.body = alert.body
        content.sound = settings.notificationSound ? .default : nil
        content.userInfo = [Self.agentKey: id]
        content.threadIdentifier = id
        // The agent's id is the request id, so a newer alert replaces the older one: one per agent.
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    private func open(_ agent: AgentID) {
        NSApp.activate()
        if let window = mainWindows.allObjects.first(where: { $0.isVisible || $0.isMiniaturized }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
        store.pick(agent)
    }

    /// A deleted agent has nothing left to open.
    func forget(_ agent: AgentID) {
        center.removeDeliveredNotifications(withIdentifiers: [agent.raw.uuidString])
    }

    /// Once you're looking at an agent its notification is stale.
    private func clearFocusedAgent() {
        // Under the agent tree you aren't looking at it.
        guard NSApp.isActive, !store.isTreeOpen, let agent = store.layout.focusedAgent else { return }
        center.removeDeliveredNotifications(withIdentifiers: [agent.raw.uuidString])
    }

    private func watchFocus() {
        withObservationTracking {
            _ = store.layout.focusedAgent
            _ = store.isTreeOpen
        } onChange: { [weak self] in
            // onChange runs before the new value lands, so read it a turn later.
            Task { @MainActor in
                self?.clearFocusedAgent()
                self?.watchFocus()
            }
        }
    }

    // UNUserNotificationCenter calls these off the main actor.

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let raw = response.notification.request.content.userInfo[Self.agentKey] as? String
        guard let agent = raw.flatMap(UUID.init(uuidString:)) else { return }
        await open(AgentID(agent))
    }

    /// The app is frontmost when this runs, and the sidebar and pane header already say it.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [] }

    private nonisolated static let agentKey = "agentID"
}

/// What macOS allows, shared by the prompt in the main window and the pane in Settings. Permission
/// is only ever asked for from a button the person pressed.
@MainActor @Observable
final class NotificationPermission {
    static let shared = NotificationPermission()

    /// nil until macOS has said.
    private(set) var access: NotificationAccess?

    /// Called when a view appears and when the app comes forward, as System Settings can change it.
    func refresh() async {
        access = await Self.current()
    }

    func request() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        await refresh()
    }

    static func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    private nonisolated static func current() async -> NotificationAccess {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings {
                switch $0.authorizationStatus {
                case .notDetermined: continuation.resume(returning: .undetermined)
                case .denied: continuation.resume(returning: .denied)
                default: continuation.resume(returning: .allowed)
                }
            }
        }
    }
}
