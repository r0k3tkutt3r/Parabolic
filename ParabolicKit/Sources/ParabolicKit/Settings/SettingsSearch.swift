import Foundation

/// A row a search can lead to: a setting, or one of the theme colors under Edit colors.
public enum SettingTarget: Hashable, Identifiable, Sendable {
    case setting(SettingID)
    case color(ColorToken)

    static let all = SettingID.allCases.map(Self.setting) + ColorToken.allCases.map(Self.color)

    public var id: Self { self }

    public var page: SettingsPage {
        switch self {
        case .setting(let setting): setting.page
        case .color: SettingID.editColors.page
        }
    }

    public var title: String {
        switch self {
        case .setting(let setting): setting.title
        case .color(let token): token.label
        }
    }

    /// Where on its page a title like "Black" belongs, for the rows that need it.
    public var context: String? {
        switch self {
        case .setting: nil
        case .color(let token): "\(token.group.rawValue) color"
        }
    }

    private var extraWords: String {
        switch self {
        case .setting(let setting): "\(setting.page.title) \(setting.keywords)"
        case .color(let token): "\(page.title) theme \(token.group.rawValue) color"
        }
    }

    /// How many of the words only the extra words hold, or nil when one is nowhere. Lower is better.
    fileprivate func misses(_ words: [String]) -> Int? {
        let title = searchWords(title)
        let extra = searchWords(extraWords)
        var misses = 0
        for word in words where !title.contains(where: { $0.hasPrefix(word) }) {
            guard extra.contains(where: { $0.hasPrefix(word) }) else { return nil }
            misses += 1
        }
        // There are too many colors for one to show on its page's or its group's name alone.
        if case .color = self, misses == words.count { return nil }
        return misses
    }
}

/// The settings on one page that a search found, best first.
public struct SettingsMatches: Equatable, Identifiable, Sendable {
    public let page: SettingsPage
    public let targets: [SettingTarget]

    public var id: SettingsPage { page }
}

public enum SettingsSearch {
    /// Every word typed has to start a word of the setting's title, page or keywords, whatever its case
    /// and accents. The page with the best match comes first.
    public static func matches(for query: String) -> [SettingsMatches] {
        let words = searchWords(query)
        guard !words.isEmpty else { return [] }
        let found = SettingTarget.all.compactMap { target in target.misses(words).map { (target: target, misses: $0) } }
        return Dictionary(grouping: found, by: \.target.page)
            .map { page, matches in (page: page, matches: matches.sorted { $0.misses < $1.misses }) }
            .sorted { ($0.matches[0].misses, order($0.page)) < ($1.matches[0].misses, order($1.page)) }
            .map { SettingsMatches(page: $0.page, targets: $0.matches.map(\.target)) }
    }

    private static func order(_ page: SettingsPage) -> Int { SettingsPage.allCases.firstIndex(of: page)! }
}

private func searchWords(_ text: String) -> [String] {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        .split { !$0.isLetter && !$0.isNumber }
        .map(String.init)
}
