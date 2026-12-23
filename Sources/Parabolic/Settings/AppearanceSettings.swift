import SwiftUI
import AppKit
import ParabolicKit

struct AppearanceSettings: View {
    @Environment(AppSettings.self) private var settings
    @Environment(ThemeLibrary.self) private var library
    @Environment(\.settingReveal) private var reveal
    @Environment(\.theme) private var theme
    @State private var pageHeight: CGFloat = 600
    @State private var previewHeight: CGFloat = 380
    @State private var showsColors = false

    var body: some View {
        @Bindable var settings = settings
        VStack(spacing: 0) {
            // Above the settings, so a color edit and its effect stay on screen together.
            ScrollView {
                ThemePreview()
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
            }
            .frame(height: min(previewHeight, pageHeight * 0.5))
            Rectangle().fill(theme[.divider]).frame(height: 1)
            SettingsScroll {
                if !library.problems.isEmpty {
                    SettingGroup("Problems") {
                        ForEach(library.problems) { ThemeProblemRow(problem: $0) }
                    }
                }
                SettingGroup("Look") {
                    SettingRow(.appearance) { title in
                        Picker(title, selection: $settings.appearance) {
                            ForEach(AppearanceMode.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    SettingRow(.theme, "Themes are JSON files you can copy and edit, and changes saved in another editor apply at once. Updates never overwrite a built-in theme you've edited. Restore Original Colors brings the shipped ones.") { title in
                        HStack {
                            Picker(title, selection: $settings.themeName) {
                                ForEach(library.themes, id: \.name) { Text($0.name).tag($0.name) }
                            }
                            themeMenu
                        }
                    }
                    SettingRow(.glass) { title in
                        Picker(title, selection: $settings.glass) {
                            ForEach(GlassStyle.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    SettingRow(.motion) { title in
                        Picker(title, selection: $settings.motion) {
                            ForEach(MotionPreference.allCases) { Text($0.label).tag($0) }
                        }
                    }
                    SettingRow(.highlights, "Glows, gradients and a sweep of color where something happens. Increase Contrast and Reduce Transparency turn the glows off, and Reduce Motion the sweep.") { title in
                        Toggle(title, isOn: $settings.showsHighlights)
                    }
                }
                ColorEditor(themeName: settings.themeName, isExpanded: $showsColors)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pageHeight = $0 }
        .onChange(of: reveal, initial: true) {
            if case .color = reveal?.target { showsColors = true }
        }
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
    @Environment(\.chrome) private var chrome

    private var isFailedAction: Bool { problem.kind == .saveFailed || problem.kind == .trashFailed }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(problem.title)
                    .font(chrome.name)
                    .foregroundStyle(theme[.textPrimary])
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme[.errorTint])
            }
            Text(detail)
                .font(chrome.caption)
                .foregroundStyle(theme[.textSecondary])
                .textSelection(.enabled)
            HStack {
                Button("Retry", action: retry)
                Button("Show in Finder", action: reveal)
                if isFailedAction {
                    Button("Dismiss") { library.dismiss(problem) }
                }
            }
        }
        .padding(.vertical, 10)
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

/// Every token of the selected theme, behind a button, with a warning beside any color that is hard
/// to read. Warnings never stop an edit.
private struct ColorEditor: View {
    let themeName: String
    @Binding var isExpanded: Bool
    @Environment(ThemeLibrary.self) private var library

    var body: some View {
        let file = library.file(named: themeName).resolved
        let failures = ThemeContrast.failures(in: file)
        let lowPairs = Set(failures.map(\.pair)).count
        SettingGroup("Colors") {
            SettingRow(.editColors, library.isUnreadable(themeName) ? "Fix \(themeName).json to edit its colors." : nil,
                       warning: lowPairs == 0 ? nil : lowPairs == 1 ? "1 pair is hard to read" : "\(lowPairs) pairs are hard to read") { _ in
                Button(isExpanded ? "Hide Colors" : "Show Colors") { isExpanded.toggle() }
            }
        }
        if isExpanded {
            ForEach(ColorToken.Group.allCases) { group in
                SettingGroup(group.rawValue) {
                    ForEach(ColorToken.allCases.filter { $0.group == group }) { token in
                        ColorRow(token: token, themeName: themeName, pair: file.colors[token]!,
                                 failures: failures.filter { $0.pair.foreground == token || $0.pair.background == token })
                            .disabled(library.isUnreadable(themeName))
                    }
                }
            }
        }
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
        SettingRow(target: .color(token), warning: warning) { _ in
            HStack(spacing: 14) {
                well(\.light, appearance: "Light appearance")
                well(\.dark, appearance: "Dark appearance")
            }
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
        .help(appearance)
    }
}
