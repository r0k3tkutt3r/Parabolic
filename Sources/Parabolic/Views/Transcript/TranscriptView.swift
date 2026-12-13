import SwiftUI
import ParabolicKit
import ThinkingOrbs

struct TranscriptView: View {
    let items: [TranscriptItem]
    let status: AgentStatus
    var activity: AgentActivity?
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
                // A streaming reasoning row already carries its own orb, so the banner steps aside.
                if status == .working, activity != .reasoning {
                    let current = activity ?? .thinking
                    ZStack(alignment: .leading) {
                        ThinkingOrbLabel(current.label + "…", design: current.orb, isPaused: motion.reduced)
                            .font(type.secondary)
                            .foregroundStyle(theme[.textSecondary])
                            .id(current.orb)
                            .transition(.opacity.animation(.easeInOut(duration: 0.25)))
                    }
                    .padding(.top, 14)
                    .padding(.vertical, 4)
                    .transition(.opacity)
                }
            }
            .animation(motion.spring, value: items.count)
            .animation(motion.spring, value: status == .working && activity != .reasoning)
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

#Preview("Transcript") {
    TranscriptView(items: PreviewData.items, status: .working, activity: .tool(.searching))
        .frame(width: 800, height: 700)
}

#Preview("Approvals") {
    TranscriptView(items: PreviewData.approvalItems, status: .awaitingApproval,
                   keyTargetID: PreviewData.approvalItems.newestPendingApproval?.id)
        .frame(width: 800, height: 700)
}
