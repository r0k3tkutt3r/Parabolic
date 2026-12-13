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
