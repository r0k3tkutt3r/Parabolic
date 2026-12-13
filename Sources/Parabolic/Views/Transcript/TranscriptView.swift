import SwiftUI
import ParabolicKit

struct TranscriptView: View {
    let items: [TranscriptItem]
    let status: AgentStatus
    /// The pending approval Return and Escape answer, if any.
    var keyTargetID: String?

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isNearBottom = true

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(items) { item in
                    TranscriptRow(item: item, isKeyTarget: item.id == keyTargetID).equatable()
                }
                if status == .working {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Working…").foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(.horizontal, Layout.columnPadding)
            .padding(.vertical, 20)
            .frame(maxWidth: Layout.columnWidth)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        // Recomputed only when a scroll gesture ends, so content growth between two layout
        // passes cannot flip it and stop following a streaming reply.
        .onScrollPhaseChange { _, phase, context in
            if phase == .idle { isNearBottom = Self.isNearBottom(context.geometry) }
        }
        .onChange(of: items.last) { follow() }
        .onChange(of: items.count) { follow() }
        .onChange(of: status) { follow() }
        .onChange(of: items.last?.id) {
            if case .user = items.last {
                isNearBottom = true
                follow()
            }
        }
    }

    private func follow() {
        if isNearBottom { position.scrollTo(edge: .bottom) }
    }

    private static func isNearBottom(_ geometry: ScrollGeometry) -> Bool {
        geometry.visibleRect.maxY >= geometry.contentSize.height - 80
    }
}

#Preview("Transcript") {
    TranscriptView(items: PreviewData.items, status: .working)
        .frame(width: 800, height: 700)
}

#Preview("Approvals") {
    TranscriptView(items: PreviewData.approvalItems, status: .awaitingApproval,
                   keyTargetID: PreviewData.approvalItems.newestPendingApproval?.id)
        .frame(width: 800, height: 700)
}
