import SwiftUI
import AppKit
import ParabolicKit

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Appearance", systemImage: "paintpalette") { AppearanceSettings() }
            Tab("Fonts", systemImage: "textformat") { FontSettings() }
            Tab("Agents", systemImage: "sparkles") { AgentSettings() }
            Tab("Notifications", systemImage: "bell") { NotificationSettings() }
            Tab("Composer", systemImage: "keyboard") { ComposerSettings() }
        }
        .frame(width: 580)
    }
}

private struct AppearanceSettings: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ThemeLibrary.self) private var library

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Picker("Appearance", selection: $settings.appearance) {
                    ForEach(AppearanceMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Theme") {
                    HStack {
                        Picker("Theme", selection: $settings.themeName) {
                            ForEach(library.themes, id: \.name) { Text($0.name).tag($0.name) }
                        }
                        .labelsHidden()
                        themeMenu
                    }
                }
                Picker("Glass", selection: $settings.glass) {
                    ForEach(GlassStyle.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Motion", selection: $settings.motion) {
                    ForEach(MotionPreference.allCases) { Text($0.label).tag($0) }
                }
            } footer: {
                Text("Themes are JSON files you can copy and edit, and changes saved in another editor apply at once. Built-in themes update with the app, so duplicate one before customizing it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ForEach(ColorToken.Group.allCases) { group in
                Section(group.rawValue) {
                    ForEach(ColorToken.allCases.filter { $0.group == group }) { token in
                        ColorRow(token: token, themeName: settings.themeName)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 620)
    }

    private var themeMenu: some View {
        Menu {
            Button("Duplicate") { settings.themeName = library.duplicate(settings.themeName) }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([library.url(for: settings.themeName)])
            }
            Divider()
            if library.isBuiltIn(settings.themeName) {
                Button("Restore Original Colors") { library.restoreBuiltIn(settings.themeName) }
            } else {
                Button("Move to Trash", role: .destructive) {
                    library.moveToTrash(settings.themeName)
                    settings.themeName = ThemeFile.parabolic.name
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// One token's light and dark colors. Edits apply to every open window as you drag.
private struct ColorRow: View {
    let token: ColorToken
    let themeName: String
    @Environment(ThemeLibrary.self) private var library

    var body: some View {
        LabeledContent(token.label) {
            HStack(spacing: 14) {
                well(\.light, help: "Light appearance")
                well(\.dark, help: "Dark appearance")
            }
        }
    }

    private var pair: ColorPair {
        library.themes.first { $0.name == themeName }?.colors[token] ?? Theme.standard.file.colors[token]!
    }

    private func well(_ side: WritableKeyPath<ColorPair, String>, help: String) -> some View {
        ColorPicker(help, selection: Binding(
            get: { Color(nsColor: NSColor(hex: pair[keyPath: side]) ?? .black) },
            set: { color in
                var updated = pair
                updated[keyPath: side] = NSColor(color).hex
                library.setColor(updated, for: token, in: themeName)
            }
        ), supportsOpacity: true)
        .labelsHidden()
        .help(help)
    }
}

private struct FontSettings: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.theme) private var theme

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section("Transcript") {
                FontPicker(choice: $settings.typography.transcript, families: Fonts.all, systemLabel: "System")
            }
            Section("Code") {
                FontPicker(choice: $settings.typography.code, families: Fonts.monospaced, systemLabel: "System Monospaced")
            }
            Section("Preview") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Agents write their replies in this font, with `inline code` set apart.")
                        .font(settings.typography.body)
                        .foregroundStyle(theme[.textPrimary])
                    Text("let files = try load(root).sorted()")
                        .font(settings.typography.codeFont)
                        .foregroundStyle(theme[.textPrimary])
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .padding(.vertical, 4)
            }
            Section {
                Picker("Interface size", selection: $settings.interfaceSize) {
                    ForEach(InterfaceSize.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Sets the size of sidebar rows and controls.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 520)
    }
}

private enum Fonts {
    static let all = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }.sorted()
    static let monospaced: [String] = {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        return Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName })
            .filter { !$0.hasPrefix(".") }
            .sorted()
    }()
}

private struct FontPicker: View {
    @Binding var choice: FontChoice
    let families: [String]
    let systemLabel: String

    private static let sizes: ClosedRange<Double> = 9...28

    var body: some View {
        Picker("Font", selection: $choice.family) {
            Text(systemLabel).tag(String?.none)
            Divider()
            ForEach(families, id: \.self) { Text($0).tag(Optional($0)) }
        }
        LabeledContent("Size") {
            HStack(spacing: 6) {
                TextField("Size", value: Binding(get: { choice.size },
                                                 set: { choice.size = min(max($0, Self.sizes.lowerBound), Self.sizes.upperBound) }),
                          format: .number.precision(.fractionLength(0...1)))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 48)
                Stepper("Size", value: $choice.size, in: Self.sizes, step: 0.5)
                    .labelsHidden()
                Text("pt").foregroundStyle(.secondary)
            }
        }
    }
}

private struct AgentSettings: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AgentStore.self) private var store

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Picker("New agents use", selection: $settings.defaultHarness) {
                    ForEach(HarnessKind.allCases, id: \.self) { kind in
                        Label(kind.displayName, systemImage: kind.symbol).tag(kind)
                    }
                }
                LabeledContent("Default folder") {
                    HStack {
                        Text(folderLabel)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Choose…", action: chooseFolder)
                        if settings.defaultFolder != nil {
                            Button("Clear") { settings.defaultFolder = nil }
                        }
                    }
                }
            }
            Section {
                Toggle("Show Claude's spinner verbs", isOn: $settings.showsClaudeVerbs)
            } footer: {
                Text("Claude agents say words like \"Marinating\" while they work, as Claude Code does, instead of Thinking or Reading.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Keep the Mac awake while agents work", isOn: $settings.keepsAwake)
            } footer: {
                Text("The display can still sleep, and closing the lid still puts the Mac to sleep.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("When a usage limit is reached", selection: $settings.failover) {
                    ForEach(FailoverPolicy.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text(settings.failover.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Default models") {
                ForEach(HarnessKind.allCases, id: \.self) { kind in
                    DefaultModelRow(kind: kind)
                }
            }
            Section {
                ForEach(HarnessKind.allCases, id: \.self) { kind in
                    Picker(kind.displayName, selection: Binding(get: { settings.defaultMode(for: kind) },
                                                                set: { settings.defaultModes[kind] = $0 })) {
                        ForEach(kind.permissionModes, id: \.self) { Text(kind.label(for: $0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            } header: {
                Text("Default permissions")
            } footer: {
                Text("New agents start this way. In the automatic modes the agent's own harness judges each action's risk instead of asking you.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 694)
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
        if models.isEmpty {
            TextField(kind.displayName, text: binding, prompt: Text("Model name"))
        } else {
            Picker(kind.displayName, selection: binding) {
                Text("First listed (\(models[0]))").tag("")
                Divider()
                if let current, !models.contains(current) { Text(current).tag(current) }
                ForEach(models, id: \.self) { Text($0).tag($0) }
            }
        }
    }
}

private struct ComposerSettings: View {
    @Environment(\.theme) private var theme
    @Environment(AppSettings.self) private var settings
    @Environment(CommandLibrary.self) private var commands

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Picker("Send with", selection: $settings.sendKey) {
                    ForEach(SendKey.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
            } footer: {
                Text("↩ in an empty message box shows a waiting request; on a selected approval card, ↩ allows once and ⎋ denies.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Slash commands", selection: $settings.commandSet) {
                    ForEach(HarnessKind.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Your own commands") {
                    Button("Show File") { NSWorkspace.shared.activateFileViewerSelecting([commands.openable()]) }
                }
                if let problem = commands.problem {
                    Label("Your file isn't in use. \(problem)", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(theme[.errorTint])
                }
            } footer: {
                Text("Type these names to any agent, and each runs its own equivalent. Entries in your file replace or add to the built-in ones.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 340)
    }
}

private struct NotificationSettings: View {
    @Environment(AppSettings.self) private var settings
    @State private var denied = false

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                toggle("When an agent finishes", .finished)
                toggle("When a turn fails", .failed)
                toggle("When an agent needs approval", .approval)
                Toggle("Play a sound", isOn: $settings.notificationSound)
            } footer: {
                Text("Notifications only appear while Parabolic isn't the frontmost app. One per agent: a newer one replaces the last.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if denied {
                Section {
                    LabeledContent("Notifications are turned off for Parabolic in System Settings.") {
                        Button("Open System Settings", action: Notifier.openSystemSettings)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: denied ? 300 : 240)
        .task { denied = await Notifier.isDenied }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { denied = await Notifier.isDenied }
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
