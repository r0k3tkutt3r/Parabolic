import SwiftUI
import ParabolicKit

@main
struct ParabolicApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var store = AgentStore()

    var body: some Scene {
        WindowGroup("Parabolic") {
            RootView()
                .environment(store)
                .onAppear { delegate.store = store }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) { NewAgentCommand() }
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
