import SwiftUI
import ParabolicKit

struct TranscriptView: View {
    let items: [TranscriptItem]
    let status: AgentStatus
    /// The pending approval Return and Escape answer, if any.
    var keyTargetID: String?

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isNearBottom = true
    #if DEBUG
    @State private var sweepUp = false
    #endif
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(RowContext.lines(for: items)) { line in
                    TranscriptRow(item: line.item, context: line.context, isKeyTarget: line.id == keyTargetID)
                        .equatable()
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity))
                }
                if status == .working {
                    WorkingIndicator()
                        .padding(.top, 14)
                        .transition(.opacity)
                }
            }
            .animation(motion.spring, value: items.count)
            .animation(motion.spring, value: status == .working)
            .padding(.horizontal, Layout.columnPadding)
            .padding(.top, 24)
            .padding(.bottom, 12)
            .frame(maxWidth: Layout.columnWidth)
            .frame(maxWidth: .infinity)
        }
        .background(theme[.surface])
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        // Recomputed only when a scroll gesture ends, so content growth between two layout
        // passes cannot flip it and stop following a streaming reply.
        .onScrollPhaseChange { _, phase, context in
            if phase == .idle { isNearBottom = Self.isNearBottom(context.geometry) }
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: SyntheticTranscript.scrollSweep)) { _ in
            sweepUp.toggle()
            withAnimation(.linear(duration: 20)) { position.scrollTo(edge: sweepUp ? .top : .bottom) }
        }
        #endif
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

/// Three dots that rise in turn while the agent works; still when motion is reduced.
private struct WorkingIndicator: View {
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(theme[.statusWorking])
                        .frame(width: 6, height: 6)
                        .phaseAnimator(motion.reduced ? [0.0] : [0.0, 1.0]) { dot, phase in
                            dot.offset(y: -3 * phase).opacity(0.45 + 0.55 * phase)
                        } animation: { _ in
                            .easeInOut(duration: 0.45).delay(Double(index) * 0.15)
                        }
                }
            }
            Text("Working")
                .font(type.secondary)
                .foregroundStyle(theme[.textSecondary])
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Working")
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
