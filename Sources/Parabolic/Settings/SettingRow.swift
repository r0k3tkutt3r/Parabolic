import SwiftUI
import ParabolicKit

/// A setting the window was asked to show. Its row scrolls into view and is highlighted until this clears.
struct SettingReveal: Equatable {
    let target: SettingTarget
    /// Tells apart two requests for the same row.
    let request: Int
}

extension EnvironmentValues {
    @Entry var settingReveal: SettingReveal?
}

/// A page's settings, scrolling to the one a search chose.
struct SettingsScroll<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.settingReveal) private var reveal
    @Environment(\.motion) private var motion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) { content }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task(id: reveal) {
                guard let reveal else { return }
                // A page or a group of colors that has only just opened isn't laid out yet.
                try? await Task.sleep(for: .milliseconds(50))
                withAnimation(motion.spring) { proxy.scrollTo(reveal.target, anchor: .center) }
            }
        }
    }
}

/// Settings under one heading, with a thin divider between each.
struct SettingGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(chrome.settingsHeading)
                .foregroundStyle(theme[.textPrimary])
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { Rectangle().fill(theme[.divider]).frame(height: 1) }
                        row
                    }
                }
            }
        }
    }
}

/// One setting: its title with the explanation under it, and its control at the right edge, or below
/// them when the window is too narrow for both.
struct SettingRow<Control: View>: View {
    let target: SettingTarget
    let explanation: String?
    let warning: String?
    /// Takes the title, for the control to go by with VoiceOver.
    let control: (String) -> Control
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    init(_ setting: SettingID, _ explanation: String? = nil, warning: String? = nil,
         @ViewBuilder control: @escaping (String) -> Control) {
        self.init(target: .setting(setting), explanation, warning: warning, control: control)
    }

    init(target: SettingTarget, _ explanation: String? = nil, warning: String? = nil,
         @ViewBuilder control: @escaping (String) -> Control) {
        self.target = target
        self.explanation = explanation
        self.warning = warning
        self.control = control
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) {
                // The ideal width is the least the words get before the control moves below them.
                words.frame(minWidth: 150, idealWidth: 150, maxWidth: .infinity, alignment: .leading)
                controls.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 8) {
                words
                controls.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.vertical, 10)
        .modifier(RevealedRow(target: target))
        .accessibilityElement(children: .contain)
        .id(target)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(target.title)
                .font(chrome.settingTitle)
                .foregroundStyle(theme[.textPrimary])
            if let explanation {
                Text(explanation)
                    .font(chrome.caption)
                    .foregroundStyle(theme[.textSecondary])
            }
            if let warning {
                Label {
                    Text(warning).foregroundStyle(theme[.textSecondary])
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(theme[.approvalTint])
                }
                .font(chrome.caption)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var controls: some View {
        control(target.title)
            .labelsHidden()
            .toggleStyle(.switch)
    }
}

/// Fills a row while it's the one a search has just led to.
private struct RevealedRow: ViewModifier {
    let target: SettingTarget
    @Environment(\.settingReveal) private var reveal
    @Environment(\.motion) private var motion
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let isRevealed = reveal?.target == target
        content
            .background {
                RowButtonStyle.shape.fill(theme[.selection])
                    .padding(.horizontal, -10)
                    .opacity(isRevealed ? 1 : 0)
            }
            .animation(motion.spring, value: isRevealed)
    }
}
