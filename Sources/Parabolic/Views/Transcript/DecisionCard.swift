import SwiftUI
import ParabolicKit

/// The frame of a card waiting on the user. The bar and the neutral border set it apart from code
/// output even without color.
struct DecisionCard<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.theme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: Layout.rowInset) {
            content
        }
        .padding(Layout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme[.cardFill], in: shape)
        .overlay(alignment: .leading) {
            UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, style: .continuous)
                .fill(theme[.approvalTint])
                .frame(width: 3)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(theme[.textTertiary].opacity(0.5)))
        .accessibilityElement(children: .contain)
    }
}

/// What is being decided, and what waits on it.
struct DecisionHeader: View {
    let symbol: String
    let title: String
    let line: String
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(alignment: .top, spacing: Layout.iconSpacing) {
            IconTile(symbol: symbol, tint: .approvalTint)
            VStack(alignment: .leading, spacing: Layout.metadataSpacing) {
                Text(title)
                    .font(chrome.groupTitle)
                    .foregroundStyle(theme[.approvalTint])
                    .accessibilityAddTraits(.isHeader)
                Text(line)
                    .font(chrome.status)
                    .foregroundStyle(theme[.textSecondary])
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A card's buttons: in a row while they fit, stacked when they don't, so none is ever cut off.
struct DecisionActions<Buttons: View>: View {
    @ViewBuilder var buttons: Buttons
    @Environment(\.chrome) private var chrome

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Layout.iconSpacing) { buttons.fixedSize() }
            VStack(alignment: .trailing, spacing: 8) { buttons }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .font(chrome.name)
        .buttonStyle(.bordered)
    }
}

/// What a card collapses to once it is decided or lapses: a line that opens onto everything that
/// was asked and answered, with nothing left to press.
struct DecisionRecord<Content: View>: View {
    let symbol: String
    let label: String
    let title: String
    /// Only the error tint changes the tile; any other record stays quiet.
    var tint: ColorToken?
    @ViewBuilder var content: Content
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        DisclosureCard {
            IconTile(symbol: symbol, size: 22, tint: tint)
            Text(label)
                .font(chrome.status)
                .foregroundStyle(theme[.textSecondary])
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Text(title)
                .font(chrome.status)
                .foregroundStyle(theme[.textTertiary])
                .lineLimit(1)
                .truncationMode(.middle)
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
