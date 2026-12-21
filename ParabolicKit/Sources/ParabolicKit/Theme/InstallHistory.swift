import Foundation

/// Whether this Mac has run Parabolic before. A first launch picks the newer look; someone who
/// used the app earlier keeps the one they had, even if they never touched those settings.
public enum InstallHistory {
    public static let themeKey = "themeName"
    public static let appearanceKey = "appearance"
    /// Written the first time any build seeds the theme folder.
    public static let themeVersionKey = "builtInThemesVersion"
    /// Everything else the app saves, any of which means it has been used.
    public static let otherKeys = [
        "glass", "motion", "transcriptFont", "codeFont", "interfaceSize", "defaultHarness", "defaultModels",
        "defaultModes", "defaultFolder", "sendKey", "commandSet", "showsClaudeVerbs", "keepsAwake", "failover",
        "notifyOn", "notificationSound", "tokenWindow",
    ]

    /// Clean means no saved theme or appearance, no other saved setting, no seeded themes and no workspaces.
    public static func isClean(defaults: UserDefaults, root: URL, otherKeys: [String] = otherKeys) -> Bool {
        let keys = [themeKey, appearanceKey, themeVersionKey] + otherKeys
        return keys.allSatisfy { defaults.object(forKey: $0) == nil }
            && !FileManager.default.fileExists(atPath: root.appending(path: "workspaces.json").path)
    }

    /// Saves the theme and appearance this Mac starts with, wherever none was chosen, so a later
    /// launch can't change its mind. Call before anything else is saved.
    public static func settleLook(defaults: UserDefaults, root: URL) {
        guard defaults.object(forKey: themeKey) == nil || defaults.object(forKey: appearanceKey) == nil else { return }
        let clean = isClean(defaults: defaults, root: root)
        for (key, value) in [(themeKey, clean ? ThemeFile.orbit.name : ThemeFile.parabolic.name),
                             (appearanceKey, clean ? "dark" : "system")] where defaults.object(forKey: key) == nil {
            // Settings are saved as JSON.
            defaults.set(try? JSONEncoder().encode(value), forKey: key)
        }
    }
}
