import Foundation
import Markdown
import ParabolicKit

// This file deliberately does not import SwiftUI: swift-markdown's Text, Link, Image and Table
// would collide with SwiftUI's. The views consume only MarkdownBlock.

struct MarkdownListEntry: Hashable {
    var checked: Bool?
    var blocks: [MarkdownBlock]
}

enum MarkdownBlock: Hashable {
    case paragraph(AttributedString)
    case heading(level: Int, AttributedString)
    case code(language: String?, String)
    case quote([MarkdownBlock])
    case list(start: Int?, entries: [MarkdownListEntry])
    case table(header: [AttributedString], rows: [[AttributedString]])
    case rule
}

enum MarkdownParser {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Keep the original text, including any Markdown syntax in a prompt or command.
    static func linkingURLs(in text: String) -> AttributedString? {
        guard text.utf8.contains(UInt8(ascii: ":")),
              text.contains("://") || text.range(of: "mailto:", options: .caseInsensitive) != nil,
              let detector else { return nil }
        var result = AttributedString(text)
        var found = false
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            // The detector can supply a scheme for a bare domain. Check the literal destination.
            guard let range = Range(match.range, in: text),
                  let url = LinkPolicy.url(String(text[range])),
                  let span = Range(range, in: result) else { continue }
            result[span].link = url
            found = true
        }
        return found ? result : nil
    }

    static func blocks(from text: String) -> [MarkdownBlock] {
        blocks(in: Document(parsing: text))
    }

    private static func blocks(in container: any Markup) -> [MarkdownBlock] {
        container.children.map(block)
    }

    private static func block(_ markup: any Markup) -> MarkdownBlock {
        switch markup {
        case let p as Paragraph:
            return .paragraph(inline(p))
        case let h as Heading:
            return .heading(level: h.level, inline(h))
        case let c as CodeBlock:
            let code = c.code.hasSuffix("\n") ? String(c.code.dropLast()) : c.code
            let language = c.language.flatMap { $0.isEmpty ? nil : $0 }
            return .code(language: language, code)
        case let q as BlockQuote:
            return .quote(blocks(in: q))
        case let l as UnorderedList:
            return .list(start: nil, entries: l.listItems.map(entry))
        case let l as OrderedList:
            return .list(start: Int(l.startIndex), entries: l.listItems.map(entry))
        case let t as Markdown.Table:
            return .table(header: t.head.cells.map(inline),
                          rows: t.body.rows.map { $0.cells.map(inline) })
        case is ThematicBreak:
            return .rule
        default:
            return .paragraph(AttributedString(markup.format()))
        }
    }

    private static func entry(_ item: ListItem) -> MarkdownListEntry {
        let checked = item.checkbox.map { $0 == .checked }
        return MarkdownListEntry(checked: checked, blocks: blocks(in: item))
    }

    private static func inline(_ container: any Markup) -> AttributedString {
        var out = AttributedString()
        for child in container.children { out += inlineNode(child) }
        return out
    }

    private static func inlineNode(_ markup: any Markup) -> AttributedString {
        switch markup {
        case let t as Markdown.Text:
            return linkingURLs(in: t.string) ?? AttributedString(t.string)
        case is SoftBreak:
            return AttributedString(" ")
        case is LineBreak:
            return AttributedString("\n")
        case let c as InlineCode:
            var s = AttributedString(c.code)
            s.inlinePresentationIntent = .code
            return s
        case let e as Emphasis:
            return adding(.emphasized, to: inline(e))
        case let s as Strong:
            return adding(.stronglyEmphasized, to: inline(s))
        case let s as Strikethrough:
            return adding(.strikethrough, to: inline(s))
        case let l as Markdown.Link:
            var s = inline(l)
            // The explicit destination wins, even when a blocked link has a URL for its label.
            s.link = LinkPolicy.url(l.destination)
            return s
        case let i as Markdown.Image:
            return AttributedString(i.plainText)
        default:
            return AttributedString((markup as? any InlineMarkup)?.plainText ?? markup.format())
        }
    }

    private static func adding(_ intent: InlinePresentationIntent, to string: AttributedString) -> AttributedString {
        var s = string
        for run in string.runs {
            s[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(intent)
        }
        return s
    }
}
