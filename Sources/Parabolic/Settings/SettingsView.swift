import SwiftUI
import ParabolicKit

struct SettingsView: View {
    /// Which side of the window the pages are listed on.
    private static let sidebarEdge = HorizontalEdge.leading

    @AppStorage("settingsPage") private var page = SettingsPage.appearance
    @State private var reveal: SettingReveal?
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            if Self.sidebarEdge == .leading { sidebar; divider }
            pageView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme[.surface].ignoresSafeArea())
                .environment(\.settingReveal, reveal)
            if Self.sidebarEdge == .trailing { divider; sidebar }
        }
        // 680 × 440 with the title bar, which these heights leave out.
        .frame(minWidth: 680, idealWidth: 780, maxWidth: .infinity, minHeight: 408, idealHeight: 568, maxHeight: .infinity)
        .navigationTitle(page.title)
        .task(id: reveal) {
            guard reveal != nil else { return }
            try? await Task.sleep(for: .seconds(1.3))
            if !Task.isCancelled { reveal = nil }
        }
    }

    private var sidebar: some View {
        SettingsSidebar(page: $page) { target in
            page = target.page
            reveal = SettingReveal(target: target, request: (reveal?.request ?? 0) + 1)
        }
        .frame(width: 200)
        .background(theme[.sidebar].ignoresSafeArea())
    }

    private var divider: some View {
        Rectangle().fill(theme[.divider]).frame(width: 1).ignoresSafeArea()
    }

    @ViewBuilder private var pageView: some View {
        switch page {
        case .appearance: AppearanceSettings()
        case .fonts: FontSettings()
        case .agents: AgentSettings()
        case .composer: ComposerSettings()
        case .notifications: NotificationSettings()
        case .connections: ConnectionsSettings()
        }
    }
}
