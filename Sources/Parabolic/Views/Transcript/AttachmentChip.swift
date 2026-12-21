import SwiftUI
import AppKit
import ImageIO
import ParabolicKit

/// A file attached to a message: a thumbnail for an image, a file icon otherwise, then its name.
/// With `onRemove` it is a composer chip that can be taken back out.
struct AttachmentChip: View {
    let attachment: Attachment
    var onRemove: (() -> Void)?
    @State private var thumbnail: NSImage?
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    private static let side: CGFloat = 24

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 6) {
            icon
            Text(attachment.url.lastPathComponent)
                .font(chrome.caption.weight(.medium))
                .foregroundStyle(theme[.textPrimary])
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 180, alignment: .leading)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(theme[.textSecondary])
                        .frame(width: Layout.compactHitTarget, height: Layout.compactHitTarget)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Remove \(attachment.url.lastPathComponent)")
                .accessibilityLabel("Remove \(attachment.url.lastPathComponent)")
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, onRemove == nil ? 8 : 4)
        .padding(.vertical, 3)
        .background(theme[.cardFill], in: shape)
        .overlay(shape.strokeBorder(theme[.cardStroke]))
        .help(attachment.url.path(percentEncoded: false))
        .accessibilityElement(children: onRemove == nil ? .combine : .contain)
        .task(id: attachment.url) {
            guard attachment.isImage else { return }
            thumbnail = await Self.thumbnail(of: attachment.url, side: Self.side * 2)
        }
    }

    @ViewBuilder private var icon: some View {
        if let thumbnail {
            Image(nsImage: thumbnail)
                .resizable()
                .scaledToFill()
                .frame(width: Self.side, height: Self.side)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        } else {
            IconTile(symbol: attachment.isImage ? "photo" : "doc", size: Self.side)
        }
    }

    /// Decoding only the size asked for keeps a screenshot's pixels out of memory.
    @concurrent
    private static func thumbnail(of url: URL, side: CGFloat) async -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: side]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

/// Chips side by side, wrapping onto the next line when the row is full.
struct AttachmentRow: View {
    let attachments: [Attachment]
    var alignment: HorizontalAlignment = .leading
    var onRemove: ((Attachment) -> Void)?

    var body: some View {
        WrappingRow(alignment: alignment) {
            ForEach(attachments, id: \.url) { attachment in
                AttachmentChip(attachment: attachment, onRemove: onRemove.map { remove in { remove(attachment) } })
            }
        }
    }
}

private struct WrappingRow: SwiftUI.Layout {
    var alignment: HorizontalAlignment
    private let spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) -> CGSize {
        let lines = arranged(in: proposal.width ?? .infinity, subviews: subviews)
        let width = lines.map { $0.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(max($0.count - 1, 0)) }.max() ?? 0
        let height = lines.map { $0.map(\.size.height).max() ?? 0 }.reduce(0, +) + spacing * CGFloat(max(lines.count - 1, 0))
        return CGSize(width: min(width, proposal.width ?? width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: SwiftUI.LayoutSubviews, cache: inout ()) {
        var y = bounds.minY
        for line in arranged(in: bounds.width, subviews: subviews) {
            let width = line.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(max(line.count - 1, 0))
            var x = alignment == .trailing ? bounds.maxX - width : bounds.minX
            for item in line {
                subviews[item.index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += (line.map(\.size.height).max() ?? 0) + spacing
        }
    }

    private struct Item { let index: Int; let size: CGSize }

    private func arranged(in width: CGFloat, subviews: SwiftUI.LayoutSubviews) -> [[Item]] {
        var lines: [[Item]] = [[]]
        var used: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if used > 0, used + spacing + size.width > width {
                lines.append([])
                used = 0
            }
            lines[lines.count - 1].append(Item(index: index, size: size))
            used += size.width + (used > 0 ? spacing : 0)
        }
        return lines.filter { !$0.isEmpty }
    }
}
