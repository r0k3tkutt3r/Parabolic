import SwiftUI
import ParabolicKit

@main
struct ParabolicApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var store = AgentStore()
    @State private var settings = AppSettings()
    @State private var themes = ThemeLibrary()

    var body: some Scene {
        WindowGroup("Parabolic") {
            RootView()
                .styledEnvironment()
                .environment(store)
                .environment(settings)
                .environment(themes)
                .onAppear { delegate.store = store }
        }
        .windowToolbarStyle(.unified)
        .commands {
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
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var store: AgentStore?

    func applicationWillTerminate(_ notification: Notification) {
        store?.shutdown()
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

    var body: some View {
        Divider()
        Button("Split Right") { store?.split(.row) }
            .keyboardShortcut("d")
            .disabled(store?.layout.canSplit != true)
        Button("Split Down") { store?.split(.column) }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(store?.layout.canSplit != true)
        Button("Close Pane") { closePane() }
            .keyboardShortcut("w")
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
