import Testing
@testable import ParabolicKit

@Suite struct SettingsSearchTests {
    private func settings(_ query: String) -> [SettingID] {
        SettingsSearch.matches(for: query).flatMap(\.targets).compactMap {
            if case .setting(let setting) = $0 { setting } else { nil }
        }
    }

    @Test func everySettingHasATitleOfItsOwnAndAPageInTheSidebar() {
        let shown = SettingsPage.groups.flatMap(\.self)
        #expect(shown == SettingsPage.allCases)
        #expect(SettingID.allCases.allSatisfy { !$0.title.isEmpty && shown.contains($0.page) })
        #expect(Set(SettingID.allCases.map(\.title)).count == SettingID.allCases.count)
    }

    @Test(arguments: SettingTarget.all) func everySettingAndColorIsFoundByItsTitle(_ target: SettingTarget) throws {
        let page = try #require(SettingsSearch.matches(for: target.title).first { $0.page == target.page })
        #expect(page.targets.contains(target))
    }

    @Test func extraWordsFindASettingWhoseTitleLacksThem() {
        #expect(settings("dark") == [.appearance])
        #expect(settings("sleep").first == .keepsAwake)
        #expect(Set(settings("quota")) == [.limitDisplay, .failover])
        #expect(settings("orchestrator") == [.hidesFinishedWorkers])
        #expect(settings("spawned close") == [.hidesFinishedWorkers])
    }

    @Test func aTitleRanksAboveExtraWordsWithinAPageAndBetweenPages() {
        // "Claude" is in three titles, and only a keyword of the harness picker above them.
        let agents = settings("claude").filter { $0.page == .agents }
        #expect(agents == [.claudeModel, .claudePermissions, .claudeVerbs, .newAgentHarness])
        // Appearance comes first in the sidebar, but only Agents has the word in a title.
        #expect(SettingsSearch.matches(for: "reset").map(\.page) == [.agents])
        #expect(SettingsSearch.matches(for: "permissions").map(\.page) == [.agents, .notifications])
        #expect(SettingsSearch.matches(for: "file").map(\.page) == [.appearance, .composer])
        #expect(SettingsSearch.matches(for: "commands").first?.page == .composer)
    }

    @Test func everyWordTypedHasToMatch() {
        #expect(settings("code size") == [.codeSize])
        #expect(settings("size code") == [.codeSize])
        #expect(settings("claude permissions quota").isEmpty)
        #expect(settings("agents sound").isEmpty)
        #expect(settings("notifications sound") == [.notificationSound])
    }

    @Test func caseAccentsAndPunctuationDontMatter() {
        #expect(settings("THÈME").first == .theme)
        #expect(settings("claude's spinner") == [.claudeVerbs])
        #expect(settings("  motion ") == [.motion])
    }

    @Test func aWordMatchesFromItsStartOnly() {
        // "Motion" ends in "on", and "Composer" holds "pose".
        #expect(!settings("on").contains(.motion))
        #expect(settings("pose").isEmpty)
    }

    @Test func aPageNameFindsItsSettings() {
        #expect(Set(settings("fonts")) == Set(SettingID.allCases.filter { $0.page == .fonts }))
    }

    @Test func colorsAreFoundByLabelAndDontFloodTheirPage() {
        #expect(SettingsSearch.matches(for: "quote bar").map(\.targets) == [[.color(.quoteBar)]])
        #expect(SettingsSearch.matches(for: "terminal black").map(\.targets) == [[.color(.terminalBlack)]])
        #expect(!SettingsSearch.matches(for: "appearance").flatMap(\.targets).contains { if case .color = $0 { true } else { false } })
        #expect(settings("terminal") == [.editColors])
    }

    @Test(arguments: ["", "   ", "⌘", "zzz"]) func nothingToFindFindsNothing(_ query: String) {
        #expect(SettingsSearch.matches(for: query).isEmpty)
    }
}
