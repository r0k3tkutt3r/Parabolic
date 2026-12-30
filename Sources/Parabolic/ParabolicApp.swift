import AgentBrowser
import SwiftUI
import ParabolicKit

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
                .environment(delegate.terminals)
                .environment(delegate.keepAwake)
                .modifier(LendsOpenWindow(notifier: delegate.notifier))
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    commands.reload()
                }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) { CheckForUpdatesCommand(updates: delegate.updates) }
            CommandGroup(replacing: .newItem) { NewAgentCommand() }
            CommandGroup(after: .newItem) { ClosePaneCommand(notifier: delegate.notifier, mainStore: store) }
            CommandGroup(after: .textEditing) { FindCommands() }
            SidebarCommands()
            CommandGroup(after: .sidebar) { ViewCommands(mainStore: store) }
            CommandMenu("Agent") { AgentCommands() }
            CommandGroup(before: .windowArrangement) { FocusPaneCommands() }
            #if DEBUG
            CommandMenu("Debug") {
                Button("Add Agent with 2,000 Synthetic Messages") { SyntheticTranscript.addAgent(to: store) }
                Button("Sweep Transcript End to End") {
                    NotificationCenter.default.post(name: SyntheticTranscript.scrollSweep, object: nil)
                }
                Divider()
                ForEach(HarnessKind.allCases, id: \.self) { kind in
                    Menu("Hit \(kind.displayName)'s Usage Limit") {
                        ForEach([1, 2, 5, 10], id: \.self) { minutes in
                            Button("Resets in \(minutes) Minute\(minutes == 1 ? "" : "s")") {
                                store.injectLimit(on: kind, until: .now + Double(minutes) * 60)
                            }
                        }
                    }
                }
                Button("Clear Injected Usage Limits") { store.clearInjectedLimits() }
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
                // A Settings scene ignores windowResizability.
                .background(WindowReader { $0.styleMask.insert(.resizable) })
        }
        .defaultSize(width: 780, height: 600)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = AgentStore()
    let settings = AppSettings()
    let browsers = AgentBrowsers()
    let terminals: Terminals
    let updates = Updates()
    let keepAwake: KeepAwake
    /// Built with the delegate, ahead of applicationDidFinishLaunching: UNUserNotificationCenter needs
    /// its delegate by then, or a click that launched the app is never delivered. A View's onAppear
    /// would come too late.
    let notifier: Notifier

    override init() {
        // Panes are how Parabolic shows several agents, so no window offers to become a tab.
        NSWindow.allowsAutomaticWindowTabbing = false
        notifier = Notifier(store: store, settings: settings)
        terminals = Terminals(store: store)
        keepAwake = KeepAwake(while: { [store, settings] in settings.keepsAwake && store.hasWorkingAgent },
                              // Not through an hours-long wait for a usage limit to reset.
                              keepsDisplayOn: { [store, settings] in
                                  settings.keepsDisplayOn && store.sessions.contains { $0.status == .working }
                              })
        super.init()
        store.preferredModel = { [settings] in settings.defaultModel(for: $0) }
        store.failoverPolicy = { [settings] in settings.failover }
        store.limitDisplay = { [settings] in settings.limitDisplay }
        store.letsAgentsRename = { [settings] in settings.agentsRename }
        store.hidesFinishedWorkers = { [settings] in settings.hidesFinishedWorkers }
        store.compactAfter = { [settings] in settings.compactsSmartly ? settings.compactAfter : nil }
        store.passLimit = { [settings] in settings.limitsPasses ? settings.maxPasses : nil }
        store.browse = { [weak store, browsers] agent, action async throws(BridgeError) in
            guard let session = store?.session(agent) else { throw BridgeError("This agent is no longer in Parabolic.") }
            return try await browsers.browser(of: session).perform(action)
        }
        store.onRemove = { [browsers, terminals, notifier] in
            browsers.forget($0)
            terminals.end($0)
            notifier.forget($0)
        }
        store.onCloseTerminal = { [terminals] in terminals.end($0) }
        openBridge()
        store.followUsage()
    }

    /// Without the bridge agents still run, only alone.
    private func openBridge() {
        do {
            guard let shim = Bundle.main.url(forAuxiliaryExecutable: "parabolic-mcp") else { throw CocoaError(.fileNoSuchFile) }
            try store.openBridge(shim: shim)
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

private struct ClosePaneCommand: View {
    let notifier: Notifier
    let mainStore: AgentStore
    @FocusedValue(AgentStore.self) private var store

    var body: some View {
        Button(store?.isTreeOpen == true ? "Close Agent Tree" : "Close Pane") { closePane() }
            .keyboardShortcut("w")
    }

    /// The last pane closes the window, as ⌘W does everywhere else.
    private func closePane() {
        // The focused store can be missing for a moment while the main window is key, as in the background.
        let store = store ?? (notifier.isMain(NSApp.keyWindow) ? mainStore : nil)
        if let store, store.isTreeOpen { return store.closeTree() }
        guard let store, store.closePane(store.layout.focusedID) else {
            NSApp.keyWindow?.performClose(nil)
            return
        }
    }
}

private struct ViewCommands: View {
    let mainStore: AgentStore
    @FocusedValue(AgentStore.self) private var store

    var body: some View {
        Button(store?.isTreeOpen == true ? "Hide Agent Tree" : "Show Agent Tree") { store?.toggleTree() }
            .keyboardShortcut(.agentTree)
            .disabled(store == nil)
        // The order belongs to the app, so it can be set whichever window is key.
        FolderOrderPicker(store: mainStore).pickerStyle(.menu)
        Divider()
        // The rest act on a pane, which the tree covers.
        Group {
            Button(store?.shownPanel == nil ? "Show Side Panel" : "Hide Side Panel") {
                store?.toggleSidePanel()
            }
            .keyboardShortcut(.sidePanel)
            .disabled(store == nil)
            Button(store?.shownPanel == .browser ? "Hide Browser" : "Show Browser") { store?.togglePanel(.browser) }
                .keyboardShortcut(.browser)
                .disabled(store?.offers(.browser) != true)
            Button(store?.shownPanel == .changes ? "Hide Changes" : "Show Changes") { store?.togglePanel(.changes) }
                // Find Previous has these keys while the focused pane's Find bar is open.
                .keyboardShortcut(store?.focusedSession?.find.isOpen == true ? nil : .changes)
                .disabled(store?.offers(.changes) != true)
            let terminalRefusal = store.flatMap { store in store.terminalRefusal.map(store.words) }
            let terminalTitle = store?.showsTerminal == true ? "Hide Terminal" : "Show Terminal"
            Button(terminalRefusal.map { "\(terminalTitle) (\($0))" } ?? terminalTitle) { store?.toggleTerminal() }
                .keyboardShortcut(.terminal)
                .disabled(store?.canToggleTerminal != true)
            Divider()
            Button(store?.layout.focused.showsRawOutput == true ? "Filter Tool Output" : "Show Raw Tool Output") {
                store?.arrange { $0.toggleRawOutput(in: $0.focusedID) }
            }
            .keyboardShortcut(.rawOutput)
            .disabled(store?.availability(of: .rawOutput).isAvailable != true)
            Divider()
            splitButton("Split Right", .row)
                .keyboardShortcut("d")
            splitButton("Split Down", .column)
                .keyboardShortcut("d", modifiers: [.command, .shift])
        }
        .disabled(store?.isTreeOpen == true)
        Divider()
    }

    /// A split that isn't possible says why in its title.
    private func splitButton(_ title: String, _ axis: PaneLayout.Axis) -> some View {
        let refusal = store?.splitRefusal(axis)
        return Button(refusal.map { "\(title) (\($0))" } ?? title) { store?.split(axis) }
            .disabled(store == nil || refusal != nil)
    }
}

private struct AgentCommands: View {
    @FocusedValue(AgentStore.self) private var store
    @FocusedValue(\.renameAgent) private var renameAgent
    @FocusedValue(\.startWhenFinished) private var startWhenFinished

    var body: some View {
        Button("Next Agent") { store?.showAgent(.next); store?.closeTree() }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(store?.agent(.next) == nil)
        Button("Previous Agent") { store?.showAgent(.previous); store?.closeTree() }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(store?.agent(.previous) == nil)
        Button("Next Request") { store?.showNextRequest() }
            .keyboardShortcut("j")
            .disabled((store?.agentsNeedingInput ?? 0) == 0)
        Divider()
        Group {
            Button("Rename…") { if let agent = store?.layout.focusedAgent { renameAgent?.perform(agent) } }
                .disabled(renameAgent == nil || store?.availability(of: .rename).isAvailable != true)
            Button("Fork") { if let agent = store?.layout.focusedAgent { store?.forkAndOpen(agent) } }
                .disabled(store?.availability(of: .fork).isAvailable != true)
            Menu("Send Output To") {
                if let store, let agent = store.layout.focusedAgent { ChainTargets(agent: agent, store: store) }
            }
            .disabled(store?.availability(of: .sendOutput).isAvailable != true)
            Button("When This Finishes…") { if let agent = store?.layout.focusedAgent { startWhenFinished?.perform(agent) } }
                .disabled(startWhenFinished == nil || store?.availability(of: .startWhenFinished).isAvailable != true)
            Button("Show in Finder") {
                if let folder = store?.panelFolder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
            .disabled(store?.availability(of: .showInFinder).isAvailable != true)
            Divider()
            Button("Remove Agent…") { store?.pendingRemoval = store?.layout.focusedAgent }
                .disabled(store?.layout.focusedAgent == nil)
        }
        .disabled(store?.isTreeOpen == true)
    }
}

extension AgentStore {
    fileprivate var focusedSession: AgentSession? { layout.focusedAgent.flatMap { session($0) } }
}

private struct FindCommands: View {
    @FocusedValue(AgentStore.self) private var store

    var body: some View {
        let session = store?.focusedSession
        Divider()
        Group {
            Button("Find…") { open(session) }
                .keyboardShortcut("f")
                .disabled(session == nil)
            // With the bar closed, these open it on the last search.
            Button("Find Next") { if session?.find.isOpen == true { session?.find.next() } else { open(session) } }
                .keyboardShortcut("g")
                .disabled(session == nil)
            Button("Find Previous") { if session?.find.isOpen == true { session?.find.previous() } else { open(session) } }
                .keyboardShortcut(session?.find.isOpen == true ? KeyboardShortcut("g", modifiers: [.command, .shift]) : nil)
                .disabled(session == nil)
        }
        .disabled(store?.isTreeOpen == true)
    }

    /// An empty chat has no transcript to put the bar on. Opened anyway, it would take the keyboard
    /// when the first message appeared.
    private func open(_ session: AgentSession?) {
        if let session, !session.transcript.items.isEmpty { session.find.open() }
    }
}

private struct FocusPaneCommands: View {
    @FocusedValue(AgentStore.self) private var store

    var body: some View {
        ForEach(0..<PaneLayout.maxPanes, id: \.self) { index in
            Button("Focus Pane \(index + 1)") {
                store?.arrange { $0.focus(index: index, in: store?.paneRoom) }
                store?.closeTree()
            }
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
        content
            .onAppear { [openWindow] in notifier.openMainWindow = { openWindow(id: Notifier.mainWindowID) } }
            .background(WindowReader { notifier.adopt(mainWindow: $0) })
    }
}

/// Reports the window it lands in.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.found = found
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {}

    final class ReaderView: NSView {
        var found: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found?(window) }
        }
    }
}
