import SwiftUI
import AppKit
import ParabolicKit

struct AgentSettings: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var settings = settings
        SettingsScroll {
            SettingGroup("New agents") {
                SettingRow(.newAgentHarness) { title in
                    Picker(title, selection: $settings.defaultHarness) {
                        ForEach(HarnessKind.allCases, id: \.self) { kind in
                            Label(kind.displayName, systemImage: kind.symbol).tag(kind)
                        }
                    }
                }
                SettingRow(.defaultFolder) { _ in
                    HStack {
                        Text(folderLabel)
                            .foregroundStyle(theme[.textSecondary])
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 200, alignment: .trailing)
                        Button("Choose…", action: chooseFolder)
                        if settings.defaultFolder != nil {
                            Button("Clear") { settings.defaultFolder = nil }
                        }
                    }
                }
            }
            SettingGroup("Default models") {
                ForEach(HarnessKind.allCases, id: \.self) { DefaultModelRow(kind: $0) }
            }
            SettingGroup("Default permissions") {
                ForEach(HarnessKind.allCases, id: \.self) { kind in
                    SettingRow(kind.permissionSetting, "New \(kind.displayName) agents start this way. In \(kind.label(for: .auto)), \(kind.displayName) judges each action's risk instead of asking you.") { title in
                        Picker(title, selection: Binding(get: { settings.defaultMode(for: kind) },
                                                         set: { settings.defaultModes[kind] = $0 })) {
                            ForEach(kind.permissionModes, id: \.self) { Text(kind.label(for: $0)).tag($0) }
                        }
                    }
                }
            }
            SettingGroup("While agents work") {
                SettingRow(.agentsRename, "Each agent picks a short name once it knows what the work is, and never replaces a name you typed. Turning this on takes effect in new conversations.") {
                    Toggle($0, isOn: $settings.agentsRename)
                }
                SettingRow(.claudeVerbs, "Claude agents say words like \"Marinating\" while they work, as Claude Code does, instead of Thinking or Reading.") {
                    Toggle($0, isOn: $settings.showsClaudeVerbs)
                }
                SettingRow(.compactsSmartly, "When a conversation gets long, agents finish what they're doing, compact it, and go on. It also counts as long at 70% of the model's window.") {
                    Toggle($0, isOn: $settings.compactsSmartly)
                }
                SettingRow(.compactAfter) { title in
                    HStack(spacing: 6) {
                        Text("\(SmartCompact.tokens(settings.compactAfter)) tokens")
                            .monospacedDigit()
                            .foregroundStyle(theme[settings.compactsSmartly ? .textPrimary : .textTertiary])
                        Stepper(title, value: $settings.compactAfter, in: 100_000...1_000_000, step: 50_000)
                    }
                    .disabled(!settings.compactsSmartly)
                }
                SettingRow(.keepsAwake, settings.keepsAwake && settings.keepsDisplayOn
                    ? "Closing the lid still puts the Mac to sleep."
                    : "The display can still sleep, and closing the lid still puts the Mac to sleep.") {
                    Toggle($0, isOn: $settings.keepsAwake)
                }
                SettingRow(.keepsDisplayOn) {
                    Toggle($0, isOn: $settings.keepsDisplayOn).disabled(!settings.keepsAwake)
                }
            }
            SettingGroup("Usage limits") {
                SettingRow(.limitDisplay) { title in
                    Picker(title, selection: $settings.limitDisplay) {
                        Text("% used").tag(LimitDisplay.used)
                        Text("% left").tag(LimitDisplay.left)
                    }
                    .pickerStyle(.segmented)
                }
                SettingRow(.failover, settings.failover.summary) { title in
                    Picker(title, selection: $settings.failover) {
                        ForEach(FailoverPolicy.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }
            SettingGroup("Working together") {
                SettingRow(.limitsPasses, "Each output sent on, and each message from one agent to another, is a pass. A message from you starts the count again.") {
                    Toggle($0, isOn: $settings.limitsPasses)
                }
                SettingRow(.maxPasses) { title in
                    HStack(spacing: 6) {
                        Text("\(settings.maxPasses) \(settings.maxPasses == 1 ? "pass" : "passes")")
                            .monospacedDigit()
                            .foregroundStyle(theme[settings.limitsPasses ? .textPrimary : .textTertiary])
                        Stepper(title, value: $settings.maxPasses, in: 1...1000)
                    }
                    .disabled(!settings.limitsPasses)
                }
                SettingRow(.hidesFinishedWorkers, "When an agent started by another agent finishes, its pane closes and its chat leaves the sidebar. It comes back if it gets more work, and typing its name in the sidebar's filter finds it.") {
                    Toggle($0, isOn: $settings.hidesFinishedWorkers)
                }
            }
        }
    }

    private var folderLabel: String {
        guard let url = settings.defaultFolder else { return "Last used" }
        return (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { settings.defaultFolder = url }
    }
}

private struct DefaultModelRow: View {
    let kind: HarnessKind
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let models = AgentStore.models(for: kind)
        let current = settings.defaultModel(for: kind)
        let binding = Binding(get: { current ?? "" }, set: { settings.setDefaultModel($0, for: kind) })
        SettingRow(kind.modelSetting) { title in
            if models.isEmpty {
                TextField(title, text: binding, prompt: Text("Model name"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
            } else {
                Picker(title, selection: binding) {
                    Text("First listed (\(models[0]))").tag("")
                    Divider()
                    if let current, !models.contains(current) { Text(current).tag(current) }
                    ForEach(models, id: \.self) { Text($0).tag($0) }
                }
            }
        }
    }
}
