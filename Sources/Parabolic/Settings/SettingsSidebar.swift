import SwiftUI
import ParabolicKit

/// The search field, and under it the pages, or the settings that match while the field holds text.
struct SettingsSidebar: View {
    private enum Focus { case field, list }

    @Binding var page: SettingsPage
    let open: (SettingTarget) -> Void
    @State private var query = ""
    /// The result ↩ opens.
    @State private var chosen: SettingTarget?
    @FocusState private var focus: Focus?
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let matches = SettingsSearch.matches(for: query)
        VStack(spacing: 0) {
            field(matches)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if isSearching { results(matches) } else { pages }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: chosen) { _, target in
                    if let target { proxy.scrollTo(target) }
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: .list)
            .onKeyPress(.return) {
                guard isSearching else { return .ignored }
                openChosen()
                return .handled
            }
            .accessibilityLabel(isSearching ? "Matching settings" : "Settings pages")
        }
        .onKeyPress(.upArrow) { move(-1, in: matches) }
        .onKeyPress(.downArrow) { move(1, in: matches) }
        .onKeyPress(.escape) { clear() }
        // Not defaultFocus, which takes the keyboard back whenever ⌘F gives it to the field.
        .onAppear { focus = .list }
        .background {
            Button("Search Settings") { focus = .field }
                .keyboardShortcut("f")
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onChange(of: query) {
            chosen = matches.first?.targets.first
            if isSearching, matches.isEmpty { AccessibilityNotification.Announcement(Self.noMatch).post() }
        }
    }

    private static let noMatch = "No settings match."

    private func field(_ matches: [SettingsMatches]) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(theme[.textSecondary])
                .accessibilityHidden(true)
            TextField("Search settings", text: $query)
                .textFieldStyle(.plain)
                .foregroundStyle(theme[.textPrimary])
                .focused($focus, equals: .field)
                .accessibilityLabel("Search settings")
                .onSubmit {
                    openChosen()
                    focus = .field
                }
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(theme[.textTertiary])
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .font(chrome.status)
        .padding(.horizontal, 8)
        .frame(minHeight: 28)
        .background(theme[.surface], in: RowButtonStyle.shape)
        .overlay { RowButtonStyle.shape.strokeBorder(theme[focus == .field ? .accent : .cardStroke]) }
        .padding(10)
    }

    @ViewBuilder private var pages: some View {
        ForEach(SettingsPage.groups, id: \.self) { group in
            if group != SettingsPage.groups.first {
                Rectangle().fill(theme[.divider]).frame(height: 1).padding(6)
            }
            ForEach(group) { item in
                row(isSelected: item == page) {
                    page = item
                    focus = .list
                } label: {
                    HStack(spacing: Layout.iconSpacing) {
                        InterfaceSymbol(symbol: item.symbol)
                        Text(item.title).font(chrome.name)
                    }
                    .foregroundStyle(theme[.textPrimary])
                }
            }
        }
    }

    @ViewBuilder private func results(_ matches: [SettingsMatches]) -> some View {
        if matches.isEmpty {
            Text(Self.noMatch)
                .font(chrome.status)
                .foregroundStyle(theme[.textSecondary])
                .padding(8)
        }
        ForEach(matches) { match in
            Text(match.page.title)
                .font(chrome.caption.weight(.semibold))
                .foregroundStyle(theme[.textSecondary])
                .padding(.horizontal, 8)
                .padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
            ForEach(match.targets) { target in
                row(isSelected: target == chosen) {
                    chosen = target
                    focus = .list
                    open(target)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(target.title)
                            .font(chrome.status)
                            .foregroundStyle(theme[.textPrimary])
                        if let context = target.context {
                            Text(context)
                                .font(chrome.caption)
                                .foregroundStyle(theme[.textSecondary])
                        }
                    }
                    .multilineTextAlignment(.leading)
                }
                .accessibilityLabel(spoken(target))
                .id(target)
            }
        }
    }

    private func row(isSelected: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            label()
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        }
        .buttonStyle(RowButtonStyle(rest: isSelected ? .selection : nil, hover: isSelected ? .selection : .cardFill))
        // The arrow keys go through the rows, so Tab stops at the list once.
        .focusable(false)
        .overlay {
            if isSelected, focus == .list { RowButtonStyle.shape.strokeBorder(theme[.accent]) }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func spoken(_ target: SettingTarget) -> String {
        [target.title, target.context, target.page.title].compactMap(\.self).joined(separator: ", ")
    }

    private func move(_ step: Int, in matches: [SettingsMatches]) -> KeyPress.Result {
        guard isSearching else {
            guard focus == .list else { return .ignored }
            page = SettingsPage.allCases.stepped(from: page, by: step) ?? page
            return .handled
        }
        chosen = matches.flatMap(\.targets).stepped(from: chosen, by: step)
        // The keyboard stays in the field, so VoiceOver isn't told of the row by itself.
        if let chosen { AccessibilityNotification.Announcement(spoken(chosen)).post() }
        return .handled
    }

    private func openChosen() {
        if let chosen { open(chosen) }
    }

    private func clear() -> KeyPress.Result {
        guard !query.isEmpty else { return .ignored }
        query = ""
        return .handled
    }
}

extension Array where Element: Equatable {
    /// The element `step` places from another, stopping at the ends. With nothing to start from, the first.
    fileprivate func stepped(from element: Element?, by step: Int) -> Element? {
        guard let index = element.flatMap(firstIndex(of:)) else { return first }
        return self[Swift.min(Swift.max(index + step, 0), count - 1)]
    }
}
