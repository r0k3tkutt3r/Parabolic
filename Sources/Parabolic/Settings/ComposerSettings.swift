import SwiftUI
import AppKit
import ParabolicKit

struct ComposerSettings: View {
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(AppSettings.self) private var settings
    @Environment(CommandLibrary.self) private var commands

    var body: some View {
        @Bindable var settings = settings
        SettingsScroll {
            SettingGroup("Messages") {
                SettingRow(.sendKey, "↩ in an empty message box shows a waiting request; on a selected approval card, ↩ allows once and ⎋ denies.") { title in
                    Picker(title, selection: $settings.sendKey) {
                        ForEach(SendKey.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.radioGroup)
                }
            }
            SettingGroup("Commands") {
                SettingRow(.commandSet, "Type these names to any agent, and each runs its own equivalent.") { title in
                    Picker(title, selection: $settings.commandSet) {
                        ForEach(HarnessKind.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                SettingRow(.ownCommands, "Entries in your file replace or add to the built-in ones.") { _ in
                    Button("Show File") { NSWorkspace.shared.activateFileViewerSelecting([commands.openable()]) }
                }
                if let problem = commands.problem {
                    Label("Your file isn't in use. \(problem)", systemImage: "exclamationmark.triangle")
                        .font(chrome.caption)
                        .foregroundStyle(theme[.errorTint])
                        .padding(.vertical, 10)
                }
            }
        }
    }
}
