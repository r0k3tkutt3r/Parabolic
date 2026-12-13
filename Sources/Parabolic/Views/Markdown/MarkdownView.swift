import SwiftUI

struct MarkdownView: View, Equatable {
    let text: String

    var body: some View {
        BlocksView(blocks: MarkdownParser.blocks(from: text))
    }
}

private struct BlocksView: View {
    let blocks: [MarkdownBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BlockView: View {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case .paragraph(let text):
            InlineText(text).lineSpacing(3)
        case .heading(let level, let text):
            InlineText(text).font(Self.headingFont(level)).padding(.top, 4)
        case .code(_, let code):
            CodeBlockView(code: code)
        case .quote(let blocks):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(.quaternary).frame(width: 3)
                BlocksView(blocks: blocks).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .list(let start, let entries):
            VStack(alignment: .leading, spacing: 5) {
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
            Divider()
        }
    }

    @ViewBuilder
    private func marker(start: Int?, index: Int, checked: Bool?) -> some View {
        if let checked {
            Image(systemName: checked ? "checkmark.square" : "square").foregroundStyle(.secondary)
        } else if let start {
            Text("\(start + index).").foregroundStyle(.secondary).monospacedDigit()
        } else {
            Text("•").foregroundStyle(.secondary)
        }
    }

    private static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title2.bold()
        case 2: .title3.bold()
        case 3: .headline
        default: .subheadline.bold()
        }
    }
}

private struct InlineText: View {
    let text: AttributedString

    init(_ text: AttributedString) {
        var s = text
        for run in text.runs where run.inlinePresentationIntent?.contains(.code) == true {
            s[run.range].font = .system(.callout, design: .monospaced)
            s[run.range].backgroundColor = Color.primary.opacity(0.08)
        }
        self.text = s
    }

    var body: some View {
        Text(text).fixedSize(horizontal: false, vertical: true)
    }
}

private struct CodeBlockView: View {
    let code: String

    var body: some View {
        ScrollView(.horizontal) {
            Text(code)
                .font(.system(.callout, design: .monospaced))
                .fixedSize()
                .padding(10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct TableView: View {
    let header: [AttributedString]
    let rows: [[AttributedString]]

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        InlineText(cell).bold()
                    }
                }
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in InlineText(cell) }
                    }
                }
            }
            .padding(10)
        }
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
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
