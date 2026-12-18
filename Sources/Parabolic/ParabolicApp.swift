import AgentBrowser
import SwiftUI
import ParabolicKit

@main
struct ParabolicApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var themes = ThemeLibrary()
    @State private var commands = CommandLibrary()

    private var store: AgentStore { delegate.store }
    private var settings: AppSettings { delegate.settings }

    var body: some Scene {
        WindowGroup("Parabolic", id: Notifier.mainWindowID) {
            RootView()
                .styledEnvironment()
                .environment(store)
                .environment(settings)
                .environment(themes)
                .environment(commands)
                .environment(delegate.browsers)
                .modifier(LendsOpenWindow(notifier: delegate.notifier))
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    commands.reload()
                }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) { CheckForUpdatesCommand(updates: delegate.updates) }
            CommandGroup(replacing: .newItem) { NewAgentCommand() }
            CommandGroup(after: .newItem) { PaneCommands() }
            CommandGroup(before: .windowArrangement) { FocusPaneCommands() }
            #if DEBUG
            CommandMenu("Debug") {
                Button("Add Agent with 2,000 Synthetic Messages") { SyntheticTranscript.addAgent(to: store) }
                Button("Sweep Transcript End to End") {
                    NotificationCenter.default.post(name: SyntheticTranscript.scrollSweep, object: nil)
                }
            }
            #endif
        }

        Settings {
            SettingsView()
                .styledEnvironment()
                .environment(store)
                .environment(settings)
                .environment(themes)
                .environment(commands)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = AgentStore()
    let settings = AppSettings()
    let browsers = AgentBrowsers()
    let updates = Updates()
    /// Built with the delegate, ahead of applicationDidFinishLaunching: UNUserNotificationCenter needs
    /// its delegate by then, or a click that launched the app is never delivered. A View's onAppear
    /// would come too late.
    let notifier: Notifier

    override init() {
        notifier = Notifier(store: store, settings: settings)
        super.init()
        store.preferredModel = { [settings] in settings.defaultModel(for: $0) }
        store.browse = { [weak store, browsers] agent, action async throws(BridgeError) in
            guard let session = store?.session(agent) else { throw BridgeError("This agent is no longer in Parabolic.") }
            return try await browsers.browser(of: session).perform(action)
        }
        store.onRemove = { [browsers] in browsers.forget($0) }
        openBridge(retries: 5)
        store.followUsage()
    }

    /// Without the bridge agents still run, only alone. A copy of the app that is still quitting holds
    /// the socket for a moment, so this tries again.
    private func openBridge(retries: Int) {
        do {
            guard let shim = Bundle.main.url(forAuxiliaryExecutable: "parabolic-mcp") else { throw CocoaError(.fileNoSuchFile) }
            try store.openBridge(shim: shim)
        } catch let error as POSIXError where error.code == .EADDRINUSE && retries > 0 {
            Task {
                try? await Task.sleep(for: .seconds(1))
                openBridge(retries: retries - 1)
            }
        } catch {
            NSLog("Parabolic: agents can't reach each other, because the bridge didn't open: %@", String(describing: error))
            store.releaseInboxes()
        }
    }

    /// AppKit counts the invisible window that hidden browsers live in, and would leave the Dock icon
    /// with nothing to show once the main window is closed.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard hasVisibleWindows, !app.windows.contains(where: { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }),
              let openMainWindow = notifier.openMainWindow else { return true }
        openMainWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.shutdown()
    }
}

/// Wraps the closure so focus updates are not invalidated by closure identity.
struct NewAgentAction: Equatable {
    let perform: () -> Void
    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension FocusedValues {
    @Entry var newAgent: NewAgentAction?
}

private struct NewAgentCommand: View {
    @FocusedValue(\.newAgent) private var newAgent

    var body: some View {
        Button("New Agent") { newAgent?.perform() }
            .keyboardShortcut("n")
            .disabled(newAgent == nil)
    }
}

private struct PaneCommands: View {
    @FocusedValue(AgentStore.self) private var store
    @FocusedValue(\.renameAgent) private var renameAgent

    var body: some View {
        Divider()
        Button("Rename Agent…") { if let agent = store?.layout.focusedAgent { renameAgent?.perform(agent) } }
            .disabled(renameAgent == nil || store?.layout.focusedAgent == nil)
        Button("Fork Agent") { if let agent = store?.layout.focusedAgent { store?.forkAndOpen(agent) } }
            .disabled(store?.layout.focusedAgent.flatMap { store?.session($0) }?.status.isMidTurn ?? true)
        Divider()
        Button("Split Right") { store?.split(.row) }
            .keyboardShortcut("d")
            .disabled(store?.layout.canSplit != true)
        Button("Split Down") { store?.split(.column) }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(store?.layout.canSplit != true)
        Button("Close Pane") { closePane() }
            .keyboardShortcut("w")
        Divider()
        Button(store?.layout.focused.showsRawOutput == true ? "Filter Tool Output" : "Show Raw Tool Output") {
            store?.arrange { $0.toggleRawOutput(in: $0.focusedID) }
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .disabled(store?.layout.focusedAgent == nil)
        Button(browserAgent.map { store?.layout.shows(.browser($0)) == true } == true ? "Hide Browser" : "Show Browser") {
            if let browserAgent { store?.arrange { $0.toggle(.browser(browserAgent), beside: browserAgent) } }
        }
        .keyboardShortcut("b", modifiers: [.command, .shift])
        .disabled(browserAgent.map { store?.layout.shows(.browser($0)) == true || store?.layout.canSplit == true } != true)
        Button(showsChanges ? "Hide Changes" : "Show Changes") {
            if let changesAgent { store?.toggleChanges(of: changesAgent) }
        }
        .keyboardShortcut("g", modifiers: [.command, .shift])
        .disabled(changesAgent == nil || !(showsChanges || store?.layout.canSplit == true))
        Menu("Send Output To") {
            if let store, let agent = store.layout.focusedAgent { ChainTargets(agent: agent, store: store) }
        }
        .disabled(store?.layout.focusedAgent == nil || (store?.sessions.count ?? 0) < 2)
    }

    /// The agent whose folder's changes the menu shows: the focused one, or else the first agent in
    /// the folder of a focused diff pane.
    private var changesAgent: AgentID? {
        guard let store else { return nil }
        if case .diff(let folder) = store.layout.focused.content {
            return store.sessions.first { $0.folder == folder }?.id
        }
        return browserAgent
    }

    private var showsChanges: Bool {
        guard let store, let folder = changesAgent.flatMap({ store.session($0)?.folder }) else { return false }
        return store.layout.shows(.diff(folder: folder))
    }

    /// The focused agent, or the one whose browser is focused.
    private var browserAgent: AgentID? {
        switch store?.layout.focused.content {
        case .agent(let id), .browser(let id): id
        default: nil
        }
    }

    /// The last pane closes the window, as ⌘W does everywhere else.
    private func closePane() {
        guard let store, store.layout.panes.count > 1 else {
            NSApp.keyWindow?.performClose(nil)
            return
        }
        store.arrange { $0.close($0.focusedID) }
    }
}

private struct FocusPaneCommands: View {
    @FocusedValue(AgentStore.self) private var store

    var body: some View {
        ForEach(0..<PaneLayout.maxPanes, id: \.self) { index in
            Button("Focus Pane \(index + 1)") { store?.arrange { $0.focus(index: index) } }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                .disabled((store?.layout.panes.count ?? 0) <= index)
        }
        Divider()
    }
}

/// Hands the notifier a way to open the main window, for a click that arrives after it was closed.
private struct LendsOpenWindow: ViewModifier {
    let notifier: Notifier
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { [openWindow] in notifier.openMainWindow = { openWindow(id: Notifier.mainWindowID) } }
    }
}
