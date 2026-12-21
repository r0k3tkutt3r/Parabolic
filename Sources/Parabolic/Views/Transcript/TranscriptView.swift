import SwiftUI
import ParabolicKit
import ThinkingOrbs

struct TranscriptView: View {
    let items: [TranscriptItem]
    var showsRawOutput = false
    let status: AgentStatus
    var activity: AgentActivity?
    /// What the spinner says in place of the activity's own words, for the turn in progress.
    var verb: String?
    /// The approval card that has been given the keyboard, if any.
    var keyTargetID: String?
    var reveal: RowReveal?

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isNearBottom = true
    @State private var isScrolling = false
    #if DEBUG
    @State private var sweepUp = false
    #endif
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion

    private var entries: [TranscriptEntry] { OutputFilter.entries(items, raw: showsRawOutput) }

    var body: some View {
        let entries = entries
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(RowContext.lines(for: entries)) { line in
                    TranscriptRow(entry: line.entry, context: line.context, isKeyTarget: line.id == keyTargetID)
                        .equatable()
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity))
                }
                // A streaming reasoning row already carries its own orb, so the banner steps aside.
                if status == .working, activity != .reasoning {
                    let current = activity ?? .thinking
                    ZStack(alignment: .leading) {
                        ThinkingOrbLabel(current.label(verb: verb) + "…", design: current.orb, isPaused: motion.reduced)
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
        .environment(\.showsRawOutput, showsRawOutput)
        .background(theme[.surface])
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        // Recomputed only when the reader's own scroll ends, never a programmatic one, so content
        // growth between two layout passes cannot flip it and stop following a streaming reply.
        .onScrollPhaseChange { old, phase, context in
            isScrolling = phase != .idle
            if phase == .idle, old != .animating { isNearBottom = Self.isNearBottom(context.geometry) }
        }
        // The bottom anchor lands on estimated row heights; once rows are measured it can sit past
        // the content, which in a short split pane shows nothing at all. Scrolling to the last row
        // by id measures it. While a reply streams, `follow` keeps the edge in view instead.
        .onScrollGeometryChange(for: [CGFloat].self, of: { [$0.containerSize.height, $0.contentSize.height] }) { _, _ in
            if !isScrolling, status != .working { follow() }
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
        .onChange(of: reveal) {
            if let reveal { show(reveal) }
        }
        // Asked for before this view existed, as when the agent wasn't on screen.
        .onAppear {
            if let reveal, items.pendingRequests.contains(where: { $0.id == reveal.row }) { show(reveal) }
        }
        .onChange(of: items.last?.id) {
            if case .user = items.last {
                isNearBottom = true
                follow()
            }
        }
    }

    private func show(_ reveal: RowReveal) {
        isNearBottom = reveal.row == items.last?.id
        withAnimation(motion.spring) { position.scrollTo(id: reveal.row, anchor: .center) }
    }

    private func follow() {
        guard isNearBottom else { return }
        // The status can turn idle after the last row's size change, so this is the only chance to
        // land on the row itself rather than on an estimate of where it ends.
        if status != .working, let last = entries.last {
            position.scrollTo(id: last.id, anchor: .bottom)
        } else {
            position.scrollTo(edge: .bottom)
        }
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
                   keyTargetID: "approval-f")
        .frame(width: 800, height: 700)
}
