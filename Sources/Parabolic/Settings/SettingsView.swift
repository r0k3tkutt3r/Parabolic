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

/// A pane as tall as it asks for, or as the display has room for. Grouped forms scroll past that,
/// so the last setting stays reachable on a short screen and at the large interface size.
private func paneHeight(_ ideal: CGFloat) -> CGFloat {
    // The window's title bar and tabs take the rest of the screen.
    min(ideal, (NSScreen.main?.visibleFrame.height ?? ideal + 120) - 120)
}

private struct AppearanceSettings: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ThemeLibrary.self) private var library
    @State private var previewHeight: CGFloat = 380
    @State private var editsColors = false

    var body: some View {
        @Bindable var settings = settings
        let height = paneHeight(820)
        VStack(spacing: 0) {
            // Above the form, so a color edit and its effect stay on screen together.
            ScrollView {
                ThemePreview()
                    .padding([.horizontal, .top], 20)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
            }
            .frame(height: min(previewHeight, height * 0.55))
            Form {
                if !library.problems.isEmpty {
                    Section {
                        ForEach(library.problems) { ThemeProblemRow(problem: $0) }
                    }
                }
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
                    Text("Themes are JSON files you can copy and edit, and changes saved in another editor apply at once. Updates never overwrite a built-in theme you've edited. Restore Original Colors brings the shipped ones.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section {
                    ColorEditor(themeName: settings.themeName, isExpanded: $editsColors)
                }
            }
            .formStyle(.grouped)
        }
        .frame(height: height)
        // The folder watch misses an editor that writes a file in place.
        .onAppear { library.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            library.reload()
        }
    }

    private var themeMenu: some View {
        Menu {
            Button("Duplicate") {
                if let copy = library.duplicate(settings.themeName) { settings.themeName = copy }
            }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([library.url(for: settings.themeName)])
            }
            Divider()
            if library.isBuiltIn(settings.themeName) {
                Button("Restore Original Colors") { library.restoreBuiltIn(settings.themeName) }
            } else {
                Button("Move to Trash", role: .destructive) {
                    if library.moveToTrash(settings.themeName) { settings.themeName = ThemeFile.parabolic.name }
                }
            }
        } label: {
            Label("Theme actions", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// A theme file that didn't read, save or move, and what can be done about it.
private struct ThemeProblemRow: View {
    let problem: ThemeProblem
    @Environment(AppSettings.self) private var settings
    @Environment(ThemeLibrary.self) private var library
    @Environment(\.theme) private var theme

    private var isFailedAction: Bool { problem.kind == .saveFailed || problem.kind == .trashFailed }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(problem.title).fontWeight(.medium)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme[.errorTint])
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            HStack {
                Button("Retry", action: retry)
                Button("Show in Finder", action: reveal)
                if isFailedAction {
                    Button("Dismiss") { library.dismiss(problem) }
                }
            }
        }
    }

    private var detail: String {
        guard problem.kind == .unreadable, library.themes.contains(where: { $0.name == problem.theme }) else {
            return problem.message
        }
        return "\(problem.message) The last working copy is still in use."
    }

    private func retry() {
        if library.retry(problem), problem.kind == .trashFailed, settings.themeName == problem.theme {
            settings.themeName = ThemeFile.parabolic.name
        }
    }

    /// The file, or its folder when the file was never written.
    private func reveal() {
        let file = library.url(for: problem.theme)
        let exists = FileManager.default.fileExists(atPath: file.path)
        NSWorkspace.shared.activateFileViewerSelecting([exists ? file : library.folderURL])
    }
}

/// Every token of the selected theme, tucked away below the presets, with a warning beside any
/// color that is hard to read. Warnings never stop an edit.
private struct ColorEditor: View {
    let themeName: String
    @Binding var isExpanded: Bool
    @Environment(ThemeLibrary.self) private var library
    @Environment(\.theme) private var theme

    var body: some View {
        let file = library.file(named: themeName).resolved
        let failures = ThemeContrast.failures(in: file)
        let lowPairs = Set(failures.map(\.pair)).count
        DisclosureGroup(isExpanded: $isExpanded) {
            if library.isUnreadable(themeName) {
                Text("Fix \(themeName).json to edit its colors.")
                    .foregroundStyle(.secondary)
            }
            ForEach(ColorToken.Group.allCases) { group in
                Text(group.rawValue)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                ForEach(ColorToken.allCases.filter { $0.group == group }) { token in
                    ColorRow(token: token, themeName: themeName, pair: file.colors[token]!,
                             failures: failures.filter { $0.pair.foreground == token || $0.pair.background == token })
                        .disabled(library.isUnreadable(themeName))
                }
            }
        } label: {
            HStack {
                Text("Edit colors")
                Spacer()
                if lowPairs > 0 {
                    ContrastWarning(text: lowPairs == 1 ? "1 pair is hard to read" : "\(lowPairs) pairs are hard to read")
                }
            }
        }
    }
}

private struct ContrastWarning: View {
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        Label {
            Text(text).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme[.approvalTint])
        }
        .font(.caption)
    }
}

/// One token's light and dark colors. Edits apply to every open window as you drag.
private struct ColorRow: View {
    let token: ColorToken
    let themeName: String
    let pair: ColorPair
    let failures: [ContrastFailure]
    @Environment(ThemeLibrary.self) private var library

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(token.label) {
                HStack(spacing: 14) {
                    well(\.light, appearance: "Light appearance")
                    well(\.dark, appearance: "Dark appearance")
                }
            }
            if let warning { ContrastWarning(text: warning) }
        }
    }

    /// The worst failure in words, and how many more there are.
    private var warning: String? {
        guard let worst = failures.min(by: { $0.ratio / $0.pair.minimum < $1.ratio / $1.pair.minimum }) else { return nil }
        let more = failures.count - 1
        return worst.message(for: token) + (more > 0 ? ", and \(more) more" : "")
    }

    private func well(_ side: WritableKeyPath<ColorPair, String>, appearance: String) -> some View {
        ColorPicker("\(token.label), \(appearance.lowercased())", selection: Binding(
            get: { Color(nsColor: NSColor(hex: pair[keyPath: side]) ?? .black) },
            set: { color in
                var updated = pair
                updated[keyPath: side] = NSColor(color).hex
                library.setColor(updated, for: token, in: themeName)
            }
        ), supportsOpacity: true)
        .labelsHidden()
        .help(appearance)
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
        .frame(height: paneHeight(520))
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
                Toggle("Keep the display on too", isOn: $settings.keepsDisplayOn)
                    .disabled(!settings.keepsAwake)
            } footer: {
                Text(settings.keepsAwake && settings.keepsDisplayOn
                    ? "Closing the lid still puts the Mac to sleep."
                    : "The display can still sleep, and closing the lid still puts the Mac to sleep.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Show usage limits as", selection: $settings.limitDisplay) {
                    Text("% used").tag(LimitDisplay.used)
                    Text("% left").tag(LimitDisplay.left)
                }
                .pickerStyle(.segmented)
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
            Section {
                Toggle("Limit how long agents pass work to each other", isOn: $settings.limitsPasses)
                if settings.limitsPasses {
                    Stepper("Stop after \(settings.maxPasses) \(settings.maxPasses == 1 ? "pass" : "passes")", value: $settings.maxPasses, in: 1...1000)
                }
            } footer: {
                Text("Each output sent on, and each message from one agent to another, is a pass. A message from you starts the count again.")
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
        .frame(height: paneHeight(694))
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
        .frame(height: paneHeight(340))
    }
}

private struct NotificationSettings: View {
    @Environment(AppSettings.self) private var settings
    private let permission = NotificationPermission.shared

    var body: some View {
        @Bindable var settings = settings
        Form {
            if permission.access == .undetermined {
                Section {
                    LabeledContent("Notifications aren't on yet.") {
                        Button("Turn On Notifications") { Task { await permission.request() } }
                    }
                } footer: {
                    Text("macOS asks you once. Parabolic can then tell you when an agent finishes or needs you while you're in another app.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if permission.access == .denied {
                Section {
                    LabeledContent("Notifications are turned off for Parabolic in System Settings.") {
                        Button("Open System Settings", action: NotificationPermission.openSystemSettings)
                    }
                }
            }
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
        }
        .formStyle(.grouped)
        .frame(height: paneHeight(permission.access == .allowed ? 240 : 340))
        .task { await permission.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await permission.refresh() }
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
