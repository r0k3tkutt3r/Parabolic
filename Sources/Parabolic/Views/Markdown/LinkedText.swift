import SwiftUI

struct PlainLinkText: View {
    private let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        if let linked = MarkdownParser.linkingURLs(in: text) {
            LinkedText(linked)
        } else {
            Text(text)
        }
    }
}

/// Keep one selectable Text. Only SwiftUI's native links handle clicks.
struct LinkedText: View {
    private struct LinkRun: TextAttribute {
        let index: Int
    }

    private struct Region: Equatable {
        let link: LinkRun
        let rect: CGRect
    }

    private let text: AttributedString
    @Environment(\.theme) private var theme
    @State private var regions: [Region] = []
    @State private var hovered: LinkRun?

    init(_ text: AttributedString) { self.text = text }

    var body: some View {
        markedText
            .backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { proxy in
                    Color.clear
                        .onChange(of: linkRegions(layouts, in: proxy), initial: true) { _, new in
                            regions = new
                        }
                }
                .allowsHitTesting(false)
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    hovered = regions.first { $0.rect.contains(point) }?.link
                case .ended:
                    hovered = nil
                }
            }
            .pointerStyle(hovered == nil ? .horizontalText : .link)
    }

    private var markedText: Text {
        var parts = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: text.runs.count)
        // One marker spans all formatting and line breaks within a link.
        for (index, (url, range)) in text.runs[\.link].enumerated() {
            let part = Text(AttributedString(text[range]))
            if url != nil {
                let link = LinkRun(index: index)
                parts.appendInterpolation(part
                    .foregroundStyle(theme[.accent])
                    .underline(hovered == link)
                    .customAttribute(link))
            } else {
                parts.appendInterpolation(part)
            }
        }
        return Text(LocalizedStringKey(stringInterpolation: parts))
    }

    private func linkRegions(_ layouts: Text.LayoutKey.Value, in proxy: GeometryProxy) -> [Region] {
        layouts.flatMap { anchored in
            let origin = proxy[anchored.origin]
            return anchored.layout.joined().compactMap { run -> Region? in
                guard let link = run[LinkRun.self] else { return nil }
                let rect = run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y)
                return Region(link: link, rect: rect)
            }
        }
    }
}
