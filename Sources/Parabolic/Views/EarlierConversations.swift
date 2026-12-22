import SwiftUI
import ParabolicKit

/// The header's list of conversations the agent can go back to, which `/resume` also opens.
struct EarlierConversationsButton: View {
    let session: AgentSession
    @Environment(\.theme) private var theme

    var body: some View {
        let isBusy = session.status.isMidTurn
        Button {
            session.conversationSearch = session.conversationSearch == nil ? "" : nil
        } label: {
            Image(systemName: "clock.arrow.circlepath")
                .imageScale(.small)
                .frame(width: Layout.compactHitTarget, height: Layout.compactHitTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme[isBusy ? .textTertiary : .textSecondary])
        .disabled(isBusy)
        .help(isBusy ? "Earlier Conversations. Available once this turn ends" : "Earlier Conversations")
        .accessibilityLabel("Earlier Conversations")
        .popover(isPresented: Binding(get: { session.conversationSearch != nil },
                                      set: { if !$0 { session.conversationSearch = nil } }), arrowEdge: .bottom) {
            EarlierConversationsList(session: session)
        }
    }
}

private struct EarlierConversationsList: View {
    let session: AgentSession
    @Environment(AgentStore.self) private var store
    @Environment(\.theme) private var theme
    @State private var found: EarlierConversations?
    @State private var opening: String?
    @State private var problem: String?
    @FocusState private var isSearching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Search conversations", text: Binding(get: { session.conversationSearch ?? "" },
                                                            set: { if session.conversationSearch != nil { session.conversationSearch = $0 } }))
                .textFieldStyle(.roundedBorder)
                .focused($isSearching)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            if let found {
                let own = matching(found.own), fromCLI = matching(found.fromCLI)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !own.isEmpty { section("This agent", own) }
                        if !fromCLI.isEmpty { section("From the command line, in this folder", fromCLI) }
                        if own.isEmpty && fromCLI.isEmpty {
                            message(found.own.isEmpty && found.fromCLI.isEmpty ? "No earlier conversations yet." : "Nothing matches.")
                        }
                    }
                }
                .frame(maxHeight: 380)
                .fixedSize(horizontal: false, vertical: true)
                if let problem = problem ?? found.problem { message(problem) }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(12)
            }
        }
        .padding(.vertical, 8)
        .frame(width: 360)
        .onAppear { isSearching = true }
        .task { found = await store.earlierConversations(of: session) }
    }

    private func matching(_ all: [EarlierConversation]) -> [EarlierConversation] {
        let search = (session.conversationSearch ?? "").trimmingCharacters(in: .whitespaces)
        return search.isEmpty ? all : all.filter { $0.title.localizedStandardContains(search) }
    }

    @ViewBuilder private func section(_ title: String, _ conversations: [EarlierConversation]) -> some View {
        SectionTitle(title)
        ForEach(conversations) { conversation in
            PickerRow(action: { open(conversation) }) {
                Text(conversation.title).lineLimit(1).truncationMode(.tail)
            } trailing: {
                if opening == conversation.id {
                    ProgressView().controlSize(.mini)
                } else if let date = conversation.date {
                    Text(date, format: .relative(presentation: .named))
                        .font(.caption)
                        .foregroundStyle(theme[.textTertiary])
                        .fixedSize()
                }
            }
            .help(conversation.title)
        }
        .disabled(opening != nil)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(theme[.textSecondary])
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
    }

    private func open(_ conversation: EarlierConversation) {
        opening = conversation.id
        problem = nil
        Task {
            do {
                try await store.reopen(conversation, in: session)
                session.conversationSearch = nil
            } catch {
                problem = "Couldn't open this conversation."
                opening = nil
            }
        }
    }
}
