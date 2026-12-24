import SwiftUI
import AppKit

struct MarkdownView: View, Equatable {
    let text: String
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.text == rhs.text }

    var body: some View {
        BlocksView(blocks: MarkdownParser.blocks(from: text))
            .font(type.body)
            .foregroundStyle(theme[.textPrimary])
    }
}

private struct BlocksView: View {
    let blocks: [MarkdownBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BlockView: View {
    let block: MarkdownBlock
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    var body: some View {
        switch block {
        case .paragraph(let text):
            InlineText(text).lineSpacing(type.bodyLineSpacing)
        case .heading(let level, let text):
            InlineText(text, weight: .heading).font(type.heading(level)).padding(.top, level <= 2 ? 8 : 4)
        case .code(let language, let code):
            CodeBlockView(language: language, code: code)
        case .quote(let blocks):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 1.5).fill(theme[.quoteBar]).frame(width: 3)
                BlocksView(blocks: blocks).foregroundStyle(theme[.textSecondary])
            }
            .fixedSize(horizontal: false, vertical: true)
        case .list(let start, let entries):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        marker(start: start, index: index, checked: entry.checked)
                        BlocksView(blocks: entry.blocks)
                    }
                }
            }
        case .table(let header, let rows):
            TableView(header: header, rows: rows)
        case .rule:
            Rectangle().fill(theme[.divider]).frame(height: 1)
        }
    }

    @ViewBuilder
    private func marker(start: Int?, index: Int, checked: Bool?) -> some View {
        if let checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .foregroundStyle(theme[checked ? .accent : .textTertiary])
        } else if let start {
            Text("\(start + index).").foregroundStyle(theme[.textSecondary]).monospacedDigit()
        } else {
            Text("•").foregroundStyle(theme[.textTertiary])
        }
    }
}

private struct InlineText: View {
    /// Which of the text is bold before its own emphasis.
    enum Weight { case body, strong, heading }

    let text: AttributedString
    let weight: Weight
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    init(_ text: AttributedString, weight: Weight = .body) {
        self.text = text
        self.weight = weight
    }

    var body: some View {
        content
            .modifier(MatrixDecode(source: { String(text.characters) }))
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var content: some View {
        let (text, hasLinks) = styled
        if hasLinks {
            LinkedText(text)
        } else {
            Text(text)
        }
    }

    private var styled: (text: AttributedString, hasLinks: Bool) {
        var s = text
        var hasLinks = false
        // A heading's font is already its boldest, at its own size.
        let bold = weight == .heading ? nil : type.transcript.boldStandIn()
        for run in text.runs {
            if let bold, weight == .strong || run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
                s[run.range].font = bold
            }
            if run.inlinePresentationIntent?.contains(.code) == true {
                s[run.range].font = type.codeFont
                s[run.range].backgroundColor = theme[.inlineCode]
            }
            if run.link != nil { hasLinks = true }
        }
        return (s, hasLinks)
    }
}

private struct CodeBlockView: View {
    let language: String?
    let code: String
    @State private var copied = false
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.chrome) private var chrome

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language ?? "code")
                    .font(chrome.caption.weight(.semibold))
                    .foregroundStyle(theme[.textSecondary])
                Spacer(minLength: 0)
                Button(action: copy) {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(chrome.caption)
                        .foregroundStyle(theme[copied ? .statusFinished : .textSecondary])
                        .frame(minHeight: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Copy code")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
            .background(theme[.cardFill])
            Rectangle().fill(theme[.cardStroke]).frame(height: 1)
            HorizontalOverflow {
                Text(code)
                    .modifier(MatrixDecode(source: { code }))
                    .font(type.codeFont)
                    .foregroundStyle(theme[.textPrimary])
                    .lineSpacing(3)
                    .fixedSize()
                    .padding(12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme[.codeBackground], in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(theme[.cardStroke]))
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

private struct TableView: View {
    let header: [AttributedString]
    let rows: [[AttributedString]]
    @Environment(\.theme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Layout.cardRadius, style: .continuous)
        HorizontalOverflow {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        InlineText(cell, weight: .strong).bold()
                    }
                }
                Rectangle().fill(theme[.divider]).frame(height: 1)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in InlineText(cell) }
                    }
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme[.cardFill], in: shape)
        .overlay(shape.strokeBorder(theme[.cardStroke]))
    }
}

/// Scrolls sideways only when the content is wider than the column. A scroll view is an AppKit
/// view, costly to create as rows scroll into a long transcript, and most blocks fit.
private struct HorizontalOverflow<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            content
            OverflowScroll { content }
        }
    }
}

/// Fades the trailing edge while there is more to the right: overlay scrollbars stay hidden until
/// scrolled, so a cut-off word would be the only sign. Arrow keys scroll it from the keyboard.
private struct OverflowScroll<Content: View>: View {
    @ViewBuilder var content: Content
    @State private var position = ScrollPosition()
    @State private var reach = Reach()

    private struct Reach: Equatable {
        var offset: CGFloat = 0
        var limit: CGFloat = 0
    }

    var body: some View {
        ScrollView(.horizontal) { content }
            .scrollPosition($position)
            .onScrollGeometryChange(for: Reach.self) {
                Reach(offset: $0.contentOffset.x, limit: $0.contentSize.width - $0.containerSize.width)
            } action: { _, new in
                reach = new
            }
            .mask {
                HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: reach.offset < reach.limit - 1 ? 28 : 0)
                }
            }
            // Keyboard focus only, so a click to select text doesn't take focus from the composer.
            .focusable(interactions: .activate)
            .onKeyPress(.leftArrow) { scroll(by: -60) }
            .onKeyPress(.rightArrow) { scroll(by: 60) }
    }

    private func scroll(by distance: CGFloat) -> KeyPress.Result {
        position.scrollTo(x: min(max(reach.offset + distance, 0), max(reach.limit, 0)))
        return .handled
    }
}

#Preview("Markdown") {
    ScrollView {
        MarkdownView(text: PreviewData.markdown)
            .padding(24)
            .frame(width: 600)
    }
    .frame(height: 600)
}
