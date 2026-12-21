import SwiftUI
import ParabolicKit

/// A small stand-in of the main window drawn with the current theme, its conversation by the views
/// the transcript itself uses, so a theme can be judged without leaving Settings.
struct ThemePreview: View {
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 0) {
            sidebar.frame(width: 158)
            Rectangle().fill(theme[.divider]).frame(width: 1)
            conversation
        }
        .background(theme[.surface])
        .clipShape(shape)
        .overlay(shape.strokeBorder(theme[.cardStroke]))
        // The chosen typefaces, at a size that fits the window whatever size is set.
        .environment(\.typography, Typography(transcript: FontChoice(family: settings.typography.transcript.family, size: 12),
                                              code: FontChoice(family: settings.typography.code.family, size: 11)))
        .controlSize(.small)
        // A picture of the app: its buttons answer nothing.
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Theme preview: the sidebar, a conversation, a permission request and a diff")
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            row("Refactor parser", .claude, "Working", .statusWorking, selected: true)
            row("Fix flaky test", .codex, "Needs your approval", .statusAwaiting)
            row("Release notes", .claude, "Finished", .statusFinished)
            row("Upgrade deps", .codex, "Stopped with an error", .statusError)
            row("Write docs", .claude, "Idle", .statusIdle)
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(theme[.sidebar])
    }

    private func row(_ name: String, _ harness: HarnessKind, _ state: String, _ tint: ColorToken,
                     selected: Bool = false) -> some View {
        HStack(spacing: 8) {
            IconTile(symbol: harness.symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(chrome.name)
                    .foregroundStyle(theme[.textPrimary])
                Text(state)
                    .font(chrome.caption)
                    .foregroundStyle(theme[tint])
            }
            .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? theme[.selection] : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(alignment: .leading) {
            if selected { Capsule().fill(theme[.accent]).frame(width: 3).padding(.vertical, 6) }
        }
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: 10) {
            UserMessageRow(id: "preview", text: "Tidy up the parser", attachments: [])
            MarkdownView(text: """
            I'll split `Parser` in two, as [the notes](https://example.com) suggest.

            ```swift
            let files = try load(root)
            ```
            """)
            ApprovalCardView(card: ApprovalCard(approval: Approval(id: ApprovalID("preview"), tool: "Bash",
                                                                   summary: "make test")),
                             isKeyTarget: false)
            diff
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var diff: some View {
        VStack(spacing: 0) {
            line(12, 12, " ", "func load(_ root: URL) {")
            line(13, nil, "−", "    read(root)", mark: .statusError, background: .diffRemove)
            line(nil, 13, "+", "    try read(root)", mark: .statusFinished, background: .diffAdd)
        }
        .padding(.vertical, 4)
        .background(theme[.codeBackground], in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func line(_ old: Int?, _ new: Int?, _ sign: String, _ code: String,
                      mark: ColorToken? = nil, background: ColorToken? = nil) -> some View {
        HStack(spacing: 0) {
            ForEach(Array([old, new].enumerated()), id: \.offset) { _, number in
                Text(number.map(String.init) ?? " ")
                    .monospacedDigit()
                    .foregroundStyle(theme[.textTertiary])
                    .frame(width: 22, alignment: .trailing)
            }
            Text(sign)
                .foregroundStyle(mark.map { theme[$0] } ?? .clear)
                .frame(width: 18)
            Text(code)
                .foregroundStyle(theme[.textPrimary])
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11, design: .monospaced))
        .padding(.vertical, 1)
        .background(background.map { theme[$0] } ?? .clear)
    }
}
