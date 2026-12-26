import SwiftUI
import AppKit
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
    /// Gives out what `reveal` asks for, unless another transcript has shown it.
    var takeReveal: () -> RowReveal? = { nil }
    /// The pane's Find bar.
    var find: TranscriptFind?

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isNearBottom = true
    @State private var isScrolling = false
    /// The transcript goes on below what's on screen. Only for the jump button: following goes by
    /// `isNearBottom`.
    @State private var hasMoreBelow = false
    @State private var hasNewOutput = false
    @State private var sidePadding = Layout.columnPadding
    /// The row last asked for by `reveal`.
    @State private var requested: RevealTarget?
    /// A view inside a row, still to be scrolled to once what's around it has opened.
    @State private var inner: RevealTarget?
    /// Where the eagerly laid out rows begin; see `TranscriptTail`.
    @State private var tailStart: Int?
    @State private var place = ReadingPlace()
    #if DEBUG
    @State private var sweepUp = false
    #endif
    @Environment(\.theme) private var theme
    @Environment(\.typography) private var type
    @Environment(\.motion) private var motion
    @Environment(\.composerDraft) private var draft
    @Environment(\.pausesActivityOrbs) private var pausesActivityOrbs

    private var entries: [TranscriptEntry] { OutputFilter.entries(items, raw: showsRawOutput) }

    var body: some View {
        let entries = entries
        let match = find?.isOpen == true ? find?.current : nil
        let lines = RowContext.lines(for: entries)
        let tail = TranscriptTail.start(count: lines.count, after: tailStart)
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines[..<tail]) { row($0, match: match) }
                }
                .scrollTargetLayout()
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines[tail...]) { row($0, match: match) }
                }
                .scrollTargetLayout()
                // A streaming reasoning row already carries its own orb, so the banner steps aside.
                if status == .working, activity != .reasoning {
                    let current = activity ?? .thinking
                    ZStack(alignment: .leading) {
                        ThinkingOrbLabel(current.label(verb: verb) + "…", design: current.orb, isPaused: motion.reduced || pausesActivityOrbs)
                            .font(type.secondary)
                            .foregroundStyle(theme[.textSecondary])
                            .id(current.orb)
                            .transition(.opacity.animation(.easeInOut(duration: 0.25)))
                    }
                    .padding(.top, 6)
                    .padding(.vertical, 4)
                    .transition(.opacity)
                }
                Color.clear.frame(height: 0).id(ReadingPlace.endID)
                    .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .scrollView).maxY }) { [place] in place.end = $0 }
            }
            .animation(motion.spring, value: items.count)
            .animation(motion.spring, value: status == .working && activity != .reasoning)
            .padding(.horizontal, sidePadding)
            .padding(.top, 24)
            .padding(.bottom, Layout.transcriptEnd)
            .frame(maxWidth: Layout.columnWidth)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: lines.count, initial: true) { tailStart = tail }
        .environment(\.showsRawOutput, showsRawOutput)
        .background(theme[.surface])
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { sidePadding = Layout.columnPadding(for: $0) }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        // Recomputed only when the reader's own scroll ends, never a programmatic one, so content
        // growth between two layout passes cannot flip it and stop following a streaming reply.
        .onScrollPhaseChange { old, phase, context in
            isScrolling = phase != .idle
            if phase == .idle, old != .animating {
                isNearBottom = Self.isNearBottom(context.geometry)
                place.settle(on: lines.map(\.id))
            }
        }
        .modifier(KeepsPlace(place: place, followsEnd: isNearBottom, isScrolling: isScrolling, proxy: proxy))
        // The bottom anchor lands on estimated row heights; once rows are measured it can sit past
        // them. Scrolling to the last row by id measures it. While a reply streams, `follow` keeps
        // the edge in view instead.
        .onScrollGeometryChange(for: [CGFloat].self, of: { [$0.containerSize.height, $0.contentSize.height] }) { old, new in
            // A growing message box takes room from the rows even while a reply streams.
            if !isScrolling, status != .working || old[0] != new[0] { follow() }
        }
        .onScrollGeometryChange(for: Bool.self, of: { !Self.isNearBottom($0) }) { _, below in hasMoreBelow = below }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: SyntheticTranscript.scrollSweep)) { _ in
            sweepUp.toggle()
            withAnimation(.linear(duration: 20)) { position.scrollTo(edge: sweepUp ? .top : .bottom) }
        }
        #endif
        .onChange(of: items.last) { old, new in
            // The same last row, changed: a reply or a command's output still arriving.
            if !isNearBottom, old?.id == new?.id { hasNewOutput = true }
            follow()
            search()
        }
        .onChange(of: items.count) { old, new in
            if !isNearBottom, new > old { hasNewOutput = true }
            follow()
            search()
        }
        .onChange(of: status) { follow() }
        .onChange(of: isNearBottom) { if isNearBottom { hasNewOutput = false } }
        .onChange(of: reveal) {
            if let reveal = takeReveal() { show(reveal) }
        }
        // Asked for before this view existed, as when the agent wasn't on screen.
        .onAppear {
            if let reveal = takeReveal() { show(reveal) }
        }
        .onChange(of: find?.isOpen, initial: true) { search() }
        .onChange(of: find?.query) { search() }
        .onChange(of: find?.navigations) {
            guard let find, find.isOpen, let match = find.current else { return }
            show(row: match.row, RevealTarget(target: match.target, request: find.navigations, isMarked: true))
            AccessibilityNotification.Announcement(find.summary).post()
        }
        .task(id: inner) {
            guard let inner else { return }
            // The row has to arrive and open before there is anything inside it to scroll to.
            try? await Task.sleep(for: .milliseconds(motion.reduced ? 100 : 400))
            guard !Task.isCancelled else { return }
            place.centered = inner.scrollID
            withAnimation(motion.spring) { proxy.scrollTo(inner.scrollID, anchor: .center) }
        }
        .onChange(of: items.last?.id) {
            if case .user = items.last {
                isNearBottom = true
                follow()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let find, find.isOpen { FindBar(find: find, close: closeFind) }
        }
        // Animated inside the overlay, so the button coming and going never animates the transcript.
        .overlay(alignment: .bottom) {
            ZStack {
                if !isNearBottom, hasMoreBelow {
                    JumpToLatestButton(hasNewOutput: hasNewOutput, action: jumpToLatest)
                        .padding(.bottom, 10)
                        .transition(.opacity)
                }
            }
            .animation(motion.spring, value: !isNearBottom && hasMoreBelow)
        }
        }
    }

    private func row(_ line: RowContext.Line, match: SearchMatch?) -> some View {
        TranscriptRow(entry: line.entry, context: line.context, isKeyTarget: line.id == keyTargetID,
                      revealed: revealed(in: line.entry, match: match))
            .equatable()
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity))
    }

    private func revealed(in entry: TranscriptEntry, match: SearchMatch?) -> RevealTarget? {
        if let match, entry.contains(item: match.row) {
            return RevealTarget(target: match.target, request: find?.navigations ?? 0, isMarked: true)
        }
        if let requested, entry.contains(item: requested.target) { return requested }
        return nil
    }

    /// Centers a row, wherever it's folded, and stops following unless it's the last.
    private func show(row: String, _ target: RevealTarget) {
        guard let entry = entries.first(where: { $0.contains(item: row) }) else { return }
        isNearBottom = row == items.last?.id
        place.row = entry.id
        place.centered = entry.id
        withAnimation(motion.spring) { position.scrollTo(id: entry.id, anchor: .center) }
        inner = entry.id == target.target ? nil : target
    }

    private func jumpToLatest() {
        isNearBottom = true
        withAnimation(motion.spring) { follow() }
    }

    private func search() {
        if let find, find.isOpen { find.search(items) }
    }

    private func closeFind() {
        find?.close()
        // The field holds the keyboard until the bar is gone, and the message box won't take it from
        // other text.
        NSApp.keyWindow?.makeFirstResponder(nil)
        draft?.focus()
    }

    private func show(_ reveal: RowReveal) {
        // Count down so these requests stay distinct from Find's.
        let target = RevealTarget(target: reveal.row, request: min(requested?.request ?? 0, 0) - 1)
        requested = target
        show(row: reveal.row, target)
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

/// Floats over a transcript the reader has scrolled up in. The dot says there is more than before.
private struct JumpToLatestButton: View {
    let hasNewOutput: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down")
                    .accessibilityHidden(true)
                Text("Jump to latest")
                if hasNewOutput {
                    Circle().fill(theme[.accent]).frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
            }
            .font(chrome.status)
            .foregroundStyle(theme[.textPrimary])
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(theme[.surface], in: Capsule())
            .overlay(Capsule().strokeBorder(theme[.textTertiary].opacity(0.5)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityValue(hasNewOutput ? "New output below" : "")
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
