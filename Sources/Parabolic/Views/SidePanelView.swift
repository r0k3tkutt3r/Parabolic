import AppKit
import ParabolicKit
import SwiftUI

extension KeyboardShortcut {
    static let agentTree = KeyboardShortcut("t", modifiers: [.command, .shift])
    static let sidePanel = KeyboardShortcut("0", modifiers: [.command, .option])
    static let changes = KeyboardShortcut("g", modifiers: [.command, .shift])
    static let browser = KeyboardShortcut("b", modifiers: [.command, .shift])
    static let terminal = KeyboardShortcut("`", modifiers: .control)
    static let rawOutput = KeyboardShortcut("r", modifiers: [.command, .shift])

    /// As menus write it: ⇧⌘B.
    var symbols: String {
        let held: [(EventModifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return held.filter { modifiers.contains($0.0) }.map(\.1).joined() + String(key.character).uppercased()
    }
}

/// The window's right-hand panel: the focused pane's changes or browser, under a switch between them.
struct SidePanelView: View {
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            // The inspector builds this while closed too, and a diff there would load for nobody.
            if let shown = store.shownPanel {
                PanelSwitch(shown: shown)
                if shown == .browser, let session = store.panelAgent {
                    BrowserPane(session: session).id(session.id)
                } else if let folder = store.panelFolder {
                    DiffPane(folder: folder).id(folder)
                } else {
                    NoProject(choose: chooseFolder)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme[.surface])
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder the agent works in."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.arrange { $0.set(.newChat(folder: url), in: $0.focusedID) }
    }
}

private struct PanelSwitch: View {
    let shown: SidePanel
    @Environment(AgentStore.self) private var store

    var body: some View {
        // Changes is there whenever the browser is, so without a browser there is nothing to switch.
        let browser = store.availability(of: .browser)
        PaneBar {
            Picker("Side panel view", selection: Binding(get: { shown }, set: { store.show($0) })) {
                Text("Changes").tag(SidePanel.changes)
                Text("Browser").tag(SidePanel.browser)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .frame(maxWidth: .infinity)
            .disabled(!browser.isAvailable)
            .help(browser.reason ?? "")
            .accessibilityHint(browser.reason ?? "")
        }
    }
}

/// A project-less chat has no changes and no browser.
private struct NoProject: View {
    let choose: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 10) {
            Text("Choose a project folder to see its changes.")
                .font(chrome.status)
                .foregroundStyle(theme[.textSecondary])
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Choose Folder…", action: choose)
        }
        .padding(24)
        .frame(maxWidth: 300)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview("No project") {
    NoProject {}
        .frame(width: 280, height: 360)
        .background(.background)
}
