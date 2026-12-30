/// A page of the Settings window.
public enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
    case appearance, fonts
    case agents, composer, notifications, connections

    public var id: Self { self }

    /// The sidebar's order, with a separator between groups.
    public static let groups: [[SettingsPage]] = [[.appearance, .fonts], [.agents, .composer, .notifications, .connections]]

    public var title: String {
        switch self {
        case .appearance: "Appearance"
        case .fonts: "Fonts"
        case .agents: "Agents"
        case .composer: "Composer"
        case .notifications: "Notifications"
        case .connections: "Connections"
        }
    }

    public var symbol: String {
        switch self {
        case .appearance: "paintpalette"
        case .fonts: "textformat"
        case .agents: "sparkles"
        case .composer: "keyboard"
        case .notifications: "bell"
        case .connections: "puzzlepiece.extension"
        }
    }
}

/// Every setting in the app. Its row takes its title from here, so the words a search looks for are
/// the words on screen.
public enum SettingID: String, CaseIterable, Identifiable, Sendable {
    case appearance, theme, glass, motion, highlights, editColors
    case transcriptFont, transcriptSize, codeFont, codeSize, interfaceSize
    case newAgentHarness, defaultFolder
    case claudeModel, codexModel, claudePermissions, codexPermissions
    case agentsRename, claudeVerbs, compactsSmartly, compactAfter, keepsAwake, keepsDisplayOn
    case limitDisplay, failover
    case limitsPasses, maxPasses, hidesFinishedWorkers
    case sendKey, commandSet, ownCommands
    case notificationAccess, notifyFinished, notifyFailed, notifyApproval, notificationSound
    case mcpServers, plugins

    public var id: Self { self }

    public var page: SettingsPage {
        switch self {
        case .appearance, .theme, .glass, .motion, .highlights, .editColors: .appearance
        case .transcriptFont, .transcriptSize, .codeFont, .codeSize, .interfaceSize: .fonts
        case .newAgentHarness, .defaultFolder, .claudeModel, .codexModel, .claudePermissions, .codexPermissions,
             .agentsRename, .claudeVerbs, .compactsSmartly, .compactAfter, .keepsAwake, .keepsDisplayOn, .limitDisplay, .failover, .limitsPasses, .maxPasses, .hidesFinishedWorkers: .agents
        case .sendKey, .commandSet, .ownCommands: .composer
        case .notificationAccess, .notifyFinished, .notifyFailed, .notifyApproval, .notificationSound: .notifications
        case .mcpServers, .plugins: .connections
        }
    }

    public var title: String {
        switch self {
        case .appearance: "Appearance"
        case .theme: "Theme"
        case .glass: "Glass"
        case .motion: "Motion"
        case .highlights: "Highlights"
        case .editColors: "Edit colors"
        case .transcriptFont: "Transcript font"
        case .transcriptSize: "Transcript size"
        case .codeFont: "Code font"
        case .codeSize: "Code size"
        case .interfaceSize: "Interface size"
        case .newAgentHarness: "New agents use"
        case .defaultFolder: "Default folder"
        case .claudeModel: "Claude model"
        case .codexModel: "Codex model"
        case .claudePermissions: "Claude permissions"
        case .codexPermissions: "Codex permissions"
        case .agentsRename: "Let agents name their conversations"
        case .claudeVerbs: "Show Claude's spinner verbs"
        case .compactsSmartly: "Compact at good stopping points"
        case .compactAfter: "Compact after"
        case .keepsAwake: "Keep the Mac awake while agents work"
        case .keepsDisplayOn: "Keep the display on too"
        case .limitDisplay: "Show usage limits as"
        case .failover: "When a usage limit is reached"
        case .limitsPasses: "Limit how long agents pass work to each other"
        case .maxPasses: "Stop after"
        case .hidesFinishedWorkers: "Hide chats of finished workers"
        case .sendKey: "Send with"
        case .commandSet: "Slash commands"
        case .ownCommands: "Your own commands"
        case .notificationAccess: "Allow notifications"
        case .notifyFinished: "When an agent finishes"
        case .notifyFailed: "When a turn fails"
        case .notifyApproval: "When an agent needs approval"
        case .notificationSound: "Play a sound"
        case .mcpServers: "MCP servers"
        case .plugins: "Plugins"
        }
    }

    /// Words people type for this setting that aren't in its title.
    public var keywords: String {
        switch self {
        case .appearance: "dark light mode system night"
        case .theme: "palette skins presets matrix duplicate restore original json file"
        case .glass: "frosted clear solid transparency translucent blur"
        case .motion: "animations animate reduce accessibility effects"
        case .highlights: "glow halo gradient sweep shine accents effects"
        case .editColors: "custom palette contrast terminal diff status text surfaces"
        case .transcriptFont: "typeface family chat messages reading"
        case .transcriptSize: "font text bigger smaller points zoom"
        case .codeFont: "typeface family monospaced"
        case .codeSize: "font text monospaced bigger smaller points"
        case .interfaceSize: "sidebar controls scale zoom bigger smaller large small medium"
        case .newAgentHarness: "default harness provider claude codex"
        case .defaultFolder: "directory project workspace location path"
        case .claudeModel: "default models anthropic opus sonnet haiku"
        case .codexModel: "default models openai gpt"
        case .claudePermissions, .codexPermissions: "default modes ask first accept edits plan auto approve approval"
        case .agentsRename: "rename titles sessions automatic"
        case .claudeVerbs: "words marinating thinking working status"
        case .compactsSmartly: "context window tokens summary summarize long conversation automatic"
        case .compactAfter: "context window tokens limit threshold summary"
        case .keepsAwake: "sleep caffeinate idle lid energy battery"
        case .keepsDisplayOn: "sleep awake screen monitor caffeinate"
        case .limitDisplay: "quota percent used left remaining rate"
        case .failover: "quota rate switch ping-pong failover other harness reset"
        case .limitsPasses: "chains loops messages cap maximum"
        case .maxPasses: "passes chains loops count cap maximum limit"
        case .hidesFinishedWorkers: "sidebar panes orchestrator spawned close clean"
        case .sendKey: "return enter command keys shortcuts newline messages"
        case .commandSet: "claude codex names"
        case .ownCommands: "custom slash file json"
        case .notificationAccess: "turn on permissions alerts banners system macos"
        case .notifyFinished: "done complete alerts banners notify"
        case .notifyFailed: "errors stopped alerts banners notify"
        case .notifyApproval: "permissions requests waiting alerts banners notify"
        case .notificationSound: "audio mute chime alert"
        case .mcpServers: "tools add remove sign in oauth reconnect claude codex"
        case .plugins: "extensions marketplace install uninstall skills hooks claude codex"
        }
    }
}

extension HarnessKind {
    public var modelSetting: SettingID {
        switch self {
        case .claude: .claudeModel
        case .codex: .codexModel
        }
    }

    public var permissionSetting: SettingID {
        switch self {
        case .claude: .claudePermissions
        case .codex: .codexPermissions
        }
    }
}
