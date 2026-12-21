import SwiftUI

struct SuggestionRow: Identifiable {
    let id: String
    let title: String
    let detail: String
}

struct SuggestionList: View {
    let rows: [SuggestionRow]
    let selectedID: String?
    let label: String
    /// The room there is for it; it scrolls within that, and always shows at least one row.
    var maxHeight = CGFloat.infinity
    let onPick: (SuggestionRow) -> Void
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type

    /// Six rows fit above the message box in a quarter of the window.
    private static let maxRows = 6
    private static let inset: CGFloat = 5

    private var rowHeight: CGFloat { (type.code.size * 1.3).rounded(.up) + 12 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ScrollViewReader { proxy in
            ScrollView { rowList }
                .onChange(of: selectedID) { if let selectedID { proxy.scrollTo(selectedID) } }
        }
        .frame(height: max(min(CGFloat(min(rows.count, Self.maxRows)) * rowHeight + 2 * Self.inset, maxHeight),
                           rowHeight + 2 * Self.inset))
        .background(theme[.composer], in: shape)
        .overlay(shape.strokeBorder(theme[.cardStroke]))
        .clipShape(shape)
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private var rowList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { suggestion in
                let isSelected = suggestion.id == selectedID
                Button { onPick(suggestion) } label: {
                    HStack(spacing: 12) {
                        Text(suggestion.title)
                            .font(type.codeFont)
                            .foregroundStyle(theme[.textPrimary])
                        Text(suggestion.detail)
                            .font(type.caption)
                            .foregroundStyle(theme[.textSecondary])
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: rowHeight)
                    .background(theme[.userBubble].opacity(isSelected ? 1 : 0),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .id(suggestion.id)
            }
        }
        .padding(Self.inset)
    }
}
