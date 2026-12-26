import Foundation
import Testing
@testable import ParabolicKit

@Suite struct InstallHistoryTests {
    private func environment() throws -> (UserDefaults, URL) {
        let suite = "InstallHistoryTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let root = URL.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (defaults, root)
    }

    @Test func nothingSavedAndNoWorkspacesIsACleanInstall() throws {
        let (defaults, root) = try environment()
        #expect(InstallHistory.isClean(defaults: defaults, root: root))
    }

    @Test(arguments: [InstallHistory.themeKey, InstallHistory.appearanceKey, InstallHistory.themeVersionKey, "glass"])
    func anySavedSettingMeansEarlierUse(key: String) throws {
        let (defaults, root) = try environment()
        defaults.set(Data(), forKey: key)
        #expect(!InstallHistory.isClean(defaults: defaults, root: root, otherKeys: ["glass"]))
    }

    @Test func existingWorkspacesMeanEarlierUse() throws {
        let (defaults, root) = try environment()
        try Data("{}".utf8).write(to: root.appending(path: "workspaces.json"))
        #expect(!InstallHistory.isClean(defaults: defaults, root: root))
    }

    private func saved(_ key: String, in defaults: UserDefaults) -> String? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(String.self, from: $0) }
    }

    @Test func aCleanInstallStartsOnParabolicInDark() throws {
        let (defaults, root) = try environment()
        InstallHistory.settleLook(defaults: defaults, root: root)
        #expect(saved(InstallHistory.themeKey, in: defaults) == "Parabolic")
        #expect(saved(InstallHistory.appearanceKey, in: defaults) == "dark")
    }

    @Test func someoneWhoNeverChoseALookKeepsTheOneTheyHad() throws {
        let (defaults, root) = try environment()
        defaults.set(3, forKey: InstallHistory.themeVersionKey)
        InstallHistory.settleLook(defaults: defaults, root: root)
        #expect(saved(InstallHistory.themeKey, in: defaults) == "Parabolic")
        #expect(saved(InstallHistory.appearanceKey, in: defaults) == "system")
    }

    @Test func aSavedChoiceIsKeptAndOnlyTheOtherIsFilledIn() throws {
        let (defaults, root) = try environment()
        defaults.set(try JSONEncoder().encode("Paper"), forKey: InstallHistory.themeKey)
        InstallHistory.settleLook(defaults: defaults, root: root)
        #expect(saved(InstallHistory.themeKey, in: defaults) == "Paper")
        #expect(saved(InstallHistory.appearanceKey, in: defaults) == "system")
    }

    @Test func theChoiceDoesNotFlipOnceMade() throws {
        let (defaults, root) = try environment()
        InstallHistory.settleLook(defaults: defaults, root: root)
        defaults.set(3, forKey: InstallHistory.themeVersionKey)
        try Data("{}".utf8).write(to: root.appending(path: "workspaces.json"))
        InstallHistory.settleLook(defaults: defaults, root: root)
        #expect(saved(InstallHistory.themeKey, in: defaults) == "Parabolic")
        #expect(saved(InstallHistory.appearanceKey, in: defaults) == "dark")
    }
}
