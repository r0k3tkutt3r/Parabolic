import SwiftUI
import AppKit
import ParabolicKit

enum AppearanceMode: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: Self { self }
    var label: String { rawValue.capitalized }
    /// Set on the app, not per view: `preferredColorScheme(nil)` does not hand a window back to
    /// the system appearance once another was forced.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

enum GlassStyle: String, Codable, CaseIterable, Identifiable {
    case regular, clear, solid
    var id: Self { self }
    var label: String {
        switch self {
        case .regular: "Frosted"
        case .clear: "Clear"
        case .solid: "Off (solid)"
        }
    }

    var sidebarStrength: Double {
        switch self {
        case .regular: 0.85
        case .clear: 0.55
        case .solid: 1
        }
    }
}

enum MotionPreference: String, Codable, CaseIterable, Identifiable {
    case system, reduced, full
    var id: Self { self }
    var label: String {
        switch self {
        case .system: "Follow System"
        case .reduced: "Always reduce"
        case .full: "Always animate"
        }
    }
}

enum InterfaceSize: String, Codable, CaseIterable, Identifiable {
    case small, medium, large
    var id: Self { self }
    var label: String { rawValue.capitalized }
}

enum SendKey: String, Codable, CaseIterable, Identifiable {
    case commandReturn, returnKey
    var id: Self { self }
    var label: String {
        switch self {
        case .commandReturn: "⌘↩ sends, ↩ adds a line"
        case .returnKey: "↩ sends, ⇧↩ adds a line"
        }
    }
    var glyph: String { self == .commandReturn ? "⌘↩" : "↩" }
}

/// A font family and size. A nil family means the system font (monospaced, for code).
struct FontChoice: Codable, Hashable {
    var family: String?
    var size: Double

    func font(monospaced: Bool, scale: Double = 1, weight: Font.Weight = .regular) -> Font {
        let size = (size * scale).rounded()
        if let family { return .custom(family, fixedSize: size).weight(weight) }
        return .system(size: size, weight: weight, design: monospaced ? .monospaced : .default)
    }

    func nsFont(monospaced: Bool) -> NSFont {
        if let family, let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) {
            return font
        }
        return monospaced ? .monospacedSystemFont(ofSize: size, weight: .regular) : .systemFont(ofSize: size)
    }
}

/// The fonts agent output renders in, read from the environment so a change redraws every open
/// transcript at once.
struct Typography: Equatable {
    var transcript = FontChoice(family: nil, size: 14)
    var code = FontChoice(family: nil, size: 12.5)

    var body: Font { transcript.font(monospaced: false) }
    var bodyLineSpacing: CGFloat { transcript.size * 0.28 }
    var secondary: Font { transcript.font(monospaced: false, scale: 0.9) }
    var caption: Font { transcript.font(monospaced: false, scale: 0.8) }
    var codeFont: Font { code.font(monospaced: true) }
    var codeSmall: Font { code.font(monospaced: true, scale: 0.92) }

    @MainActor func heading(_ level: Int) -> Font {
        let (scale, weight): (Double, Font.Weight) = switch level {
        case 1: (1.45, .bold)
        case 2: (1.25, .bold)
        case 3: (1.1, .semibold)
        default: (1, .semibold)
        }
        return transcript.boldStandIn(scale: scale, weight: weight)
            ?? transcript.font(monospaced: false, scale: scale, weight: weight)
    }
}

/// The fonts of the app's own labels: sidebar, headers, cards' buttons and captions. They follow the
/// interface size, never the transcript font, so a decorative reading font leaves them alone.
struct ChromeFonts: Equatable {
    var size = InterfaceSize.medium

    private var step: CGFloat {
        switch size {
        case .small: -1
        case .medium: 0
        case .large: 2
        }
    }

    var name: Font { .system(size: 13 + step, weight: .medium) }
    /// The first run's one line, and the projects a new chat can start in.
    func welcome(isCompact: Bool) -> Font { .system(size: (isCompact ? 24 : 34) + step, weight: .semibold) }
    func projectName(isCompact: Bool, isChosen: Bool) -> Font {
        .system(size: (isCompact ? 18 : 23) + step, weight: isChosen ? .semibold : .regular)
    }
    var groupTitle: Font { .system(size: 13 + step, weight: .semibold) }
    var settingsHeading: Font { .system(size: 15 + step, weight: .semibold) }
    var settingTitle: Font { .system(size: 13 + step) }
    var status: Font { .system(size: 12 + step) }
    var captionSize: CGFloat { 11 + step }
    var caption: Font { .system(size: captionSize) }
    var resultTitle: Font { .system(size: 18 + step, weight: .semibold) }
}

/// The house spring, or nothing when motion is reduced.
struct Motion: Equatable {
    var reduced = false
    var spring: Animation? { reduced ? nil : .spring(response: 0.35, dampingFraction: 0.85) }
    /// The opening page giving way to the agent it started: long enough to see the ball leave.
    var launch: Animation? { reduced ? nil : .easeIn(duration: 0.4) }
}

extension EnvironmentValues {
    @Entry var typography = Typography()
    @Entry var chrome = ChromeFonts()
    @Entry var motion = Motion()
    @Entry var glass = GlassStyle.regular
    @Entry var sendKey = SendKey.commandReturn
}

/// Everything Settings controls, persisted in UserDefaults. Each change applies live: views read
/// these through the environment.
@MainActor @Observable
final class AppSettings {
    var appearance: AppearanceMode { didSet { save(appearance, InstallHistory.appearanceKey) } }
    var themeName: String { didSet { save(themeName, InstallHistory.themeKey) } }
    var glass: GlassStyle { didSet { save(glass, "glass") } }
    var motion: MotionPreference { didSet { save(motion, "motion") } }
    /// The glows, gradients and the sweep over a finished row.
    var showsHighlights: Bool { didSet { save(showsHighlights, "showsHighlights") } }
    var typography: Typography {
        didSet { save(typography.transcript, "transcriptFont"); save(typography.code, "codeFont") }
    }
    var interfaceSize: InterfaceSize { didSet { save(interfaceSize, "interfaceSize") } }
    var defaultHarness: HarnessKind { didSet { save(defaultHarness, "defaultHarness") } }
    var defaultModels: [String: String] { didSet { save(defaultModels, "defaultModels") } }
    var defaultModes: [HarnessKind: PermissionMode] { didSet { save(defaultModes, "defaultModes") } }
    var defaultFolder: URL? { didSet { save(defaultFolder, "defaultFolder") } }
    var sendKey: SendKey { didSet { save(sendKey, "sendKey") } }
    /// The harness whose slash command names every composer takes.
    var commandSet: HarnessKind { didSet { save(commandSet, "commandSet") } }
    /// Agents name their own conversations, unless the user has.
    var agentsRename: Bool { didSet { save(agentsRename, "agentsRename") } }
    /// A worker's chat leaves the sidebar, and its pane closes, once it has finished.
    var hidesFinishedWorkers: Bool { didSet { save(hidesFinishedWorkers, "hidesFinishedWorkers") } }
    /// Claude agents' spinners say the verbs Claude's own does ("Marinating") instead of what the agent is doing.
    var showsClaudeVerbs: Bool { didSet { save(showsClaudeVerbs, "showsClaudeVerbs") } }
    /// Agents have a long conversation compacted once they've finished what they're on.
    var compactsSmartly: Bool { didSet { save(compactsSmartly, "compactsSmartly") } }
    /// How long that is, in tokens.
    var compactAfter: Int { didSet { save(compactAfter, "compactAfter") } }
    /// Holds off idle sleep while an agent works.
    var keepsAwake: Bool { didSet { save(keepsAwake, "keepsAwake") } }
    /// Holds off display sleep too, as `caffeinate -d` does. Only counts while `keepsAwake` is on.
    var keepsDisplayOn: Bool { didSet { save(keepsDisplayOn, "keepsDisplayOn") } }
    /// What agents do when a usage limit stops them.
    var failover: FailoverPolicy { didSet { save(failover, "failover") } }
    /// How the usage limits read.
    var limitDisplay: LimitDisplay { didSet { save(limitDisplay, "limitDisplay") } }
    /// Stops agents that pass work to each other after `maxPasses` times in a row.
    var limitsPasses: Bool { didSet { save(limitsPasses, "limitsPasses") } }
    var maxPasses: Int { didSet { save(maxPasses, "maxPasses") } }
    var notifyOn: Set<AgentAlert.Kind> { didSet { save(notifyOn, "notifyOn") } }
    var notificationSound: Bool { didSet { save(notificationSound, "notificationSound") } }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func load<T: Decodable>(_ key: String, _ fallback: T) -> T {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? fallback
        }
        InstallHistory.settleLook(defaults: defaults, root: AgentStore.defaultRoot)
        let fallback = Typography()
        appearance = load(InstallHistory.appearanceKey, .system)
        themeName = load(InstallHistory.themeKey, ThemeFile.parabolic.name)
        glass = load("glass", .regular)
        motion = load("motion", .system)
        showsHighlights = load("showsHighlights", true)
        typography = Typography(transcript: load("transcriptFont", fallback.transcript),
                                code: load("codeFont", fallback.code))
        interfaceSize = load("interfaceSize", .medium)
        defaultHarness = load("defaultHarness", HarnessKind.allCases[0])
        defaultModels = load("defaultModels", [:])
        defaultModes = load("defaultModes", [:])
        defaultFolder = load("defaultFolder", URL?.none)
        sendKey = load("sendKey", .commandReturn)
        commandSet = load("commandSet", HarnessKind.allCases[0])
        agentsRename = load("agentsRename", true)
        hidesFinishedWorkers = load("hidesFinishedWorkers", true)
        showsClaudeVerbs = load("showsClaudeVerbs", false)
        compactsSmartly = load("compactsSmartly", true)
        compactAfter = load("compactAfter", SmartCompact.defaultLimit)
        keepsAwake = load("keepsAwake", true)
        keepsDisplayOn = load("keepsDisplayOn", false)
        failover = load("failover", .off)
        limitDisplay = load("limitDisplay", .used)
        limitsPasses = load("limitsPasses", false)
        maxPasses = load("maxPasses", 20)
        notifyOn = load("notifyOn", Set(AgentAlert.Kind.allCases))
        notificationSound = load("notificationSound", true)
        NSApplication.shared.appearance = appearance.nsAppearance
    }

    func defaultModel(for kind: HarnessKind) -> String? {
        defaultModels[kind.rawValue].flatMap { $0.isEmpty ? nil : $0 }
    }

    func setDefaultModel(_ model: String, for kind: HarnessKind) { defaultModels[kind.rawValue] = model }

    func defaultMode(for kind: HarnessKind) -> PermissionMode { defaultModes[kind] ?? .default }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
