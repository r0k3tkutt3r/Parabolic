import Foundation

/// A conversation an agent can go back to.
public struct EarlierConversation: Identifiable, Hashable, Sendable {
    /// The harness's session or thread id.
    public let id: String
    public let title: String
    /// When it was last added to, if known.
    public let date: Date?
}

/// What the Earlier Conversations list shows.
public struct EarlierConversations: Sendable {
    /// Ones this agent had before, newest first.
    public var own: [EarlierConversation] = []
    /// Ones had in the harness's own CLI, in the same folder, newest first.
    public var fromCLI: [EarlierConversation] = []
    /// Why `fromCLI` couldn't be read.
    public var problem: String?
}

/// One conversation of the several an agent's log can hold, which `.cleared` separates. The last is
/// the current one.
struct LoggedConversation: Sendable {
    /// As written, so a line this version can't read survives being moved.
    fileprivate(set) var lines: [Data] = []
    fileprivate(set) var events: [AgentEvent] = []
    /// The harness and model the agent was on, when the user left the conversation.
    fileprivate(set) var harness: HarnessKind
    fileprivate(set) var model: String

    /// The session that has the conversation, and where to branch from it when a rewind cut its end off.
    var origin: (session: SessionRef, branch: SessionBranch?)? {
        var session: SessionRef?, isRewound = false
        for event in events {
            switch event {
            case .sessionStarted(let ref, _): (session, isRewound) = (ref, false)
            case .rewound: isRewound = true
            // The new harness hasn't got a session yet.
            case .handedOff: session = nil
            default: break
            }
        }
        guard let session else { return nil }
        guard isRewound else { return (session, nil) }
        let end = Transcript(replaying: events).items.lazy.reversed().compactMap { item -> String? in
            if case .turnEnd(_, let summary) = item { summary.checkpoint } else { nil }
        }.first
        return end.map { (session, SessionBranch(from: session, upTo: $0)) }
    }

    fileprivate var summary: EarlierConversation? {
        guard let origin else { return nil }
        let first = Transcript(replaying: events).items.lazy.compactMap { item -> String? in
            if case .user(_, let text, _) = item { EarlierConversation.title(from: text) } else { nil }
        }.first
        return first.map { EarlierConversation(id: origin.session.id, title: $0, date: nil) }
    }
}

extension EarlierConversation {
    static func title(from text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return line.map { $0.count <= 100 ? $0 : $0.prefix(99) + "…" }
    }
}

extension EventLog {
    /// Every conversation in the log. `harness` and `model` are what the agent is on now.
    func conversations(harness: HarnessKind, model: String) -> [LoggedConversation] {
        let data = (try? Data(contentsOf: url)) ?? Data()
        let decoder = JSONDecoder()
        var all = [LoggedConversation(harness: harness, model: model)]
        for line in data.split(separator: 0x0A) {
            let event = try? decoder.decode(AgentEvent.self, from: line)
            if event == .cleared {
                all.append(LoggedConversation(harness: harness, model: model))
                continue
            }
            all[all.count - 1].lines.append(line)
            if let event { all[all.count - 1].events.append(event) }
        }
        // Logs from before `.left` don't say what a conversation was on, but the handoffs after it do.
        var (harness, model) = (harness, model)
        for i in all.indices.reversed() {
            for event in all[i].events.reversed() {
                if case .left(let kind, let id) = event { (harness, model) = (kind, id); break }
            }
            (all[i].harness, all[i].model) = (harness, model)
            for case .handedOff(let handoff) in all[i].events.reversed() { (harness, model) = (handoff.from, handoff.fromModel) }
        }
        return all
    }

    /// Makes one of the conversations the current one, by moving it to the end.
    func bringBack(_ index: Int, of all: [LoggedConversation]) {
        let encoder = JSONEncoder()
        var others = all
        let chosen = others.remove(at: index)
        var data = Data()
        for var conversation in others where !conversation.lines.isEmpty {
            // Once moved, what comes after it no longer says what it was on.
            let left = conversation.events.contains { if case .left = $0 { true } else { false } }
            if !left, let line = try? encoder.encode(AgentEvent.left(conversation.harness, model: conversation.model)) {
                conversation.lines.append(line)
            }
            for line in conversation.lines { data += line + [0x0A] }
            guard let separator = try? encoder.encode(AgentEvent.cleared) else { return }
            data += separator + [0x0A]
        }
        for line in chosen.lines { data += line + [0x0A] }
        try? data.write(to: url, options: .atomic)
    }

    @concurrent
    fileprivate func earlier(harness: HarnessKind, model: String) async -> [EarlierConversation] {
        conversations(harness: harness, model: model).dropLast().reversed().compactMap(\.summary)
    }
}

/// The sessions a harness's own CLI keeps, whoever started them.
struct CLISessions: Sendable {
    /// Newest first.
    let list: @Sendable (HarnessKind, _ folder: URL) async throws -> [EarlierConversation]
    /// As much of a session as can be shown.
    let read: @Sendable (HarnessKind, _ id: String, _ folder: URL) async throws -> [AgentEvent]

    static let limit = 50

    static let live = CLISessions(list: { kind, folder in
        switch kind {
        case .claude: await ClaudeSessions().list(in: folder)
        case .codex: try await AgentStore.codexServer.sessions(in: folder)
        }
    }, read: { kind, id, folder in
        switch kind {
        case .claude: try await ClaudeSessions().read(id, in: folder)
        case .codex: try await AgentStore.codexServer.history(of: id)
        }
    })

    static let explanation = "This conversation started outside Parabolic. The agent has all of it, but only the messages are shown "
        + "here, without the commands and edits between them."
}

extension AgentStore {
    /// What the agent can go back to: its own cleared conversations, and its harness's CLI's in its folder.
    public func earlierConversations(of session: AgentSession) async -> EarlierConversations {
        let harness = session.record.harness
        var found = EarlierConversations()
        found.own = await session.log.earlier(harness: harness, model: session.record.model)
            .filter { $0.id != session.record.sessionID }
        do {
            let listed = try await cliSessions.list(harness, session.folder)
            // Another agent's current session is that agent's to go on with.
            let known = Set(found.own.map(\.id)).union(sessions.compactMap(\.record.sessionID))
            found.fromCLI = listed.filter { !known.contains($0.id) }
        } catch {
            found.problem = "Couldn't read \(harness.displayName)'s own conversations."
        }
        return found
    }

    /// Goes back to a conversation in place. The one it leaves joins the earlier ones.
    public func reopen(_ conversation: EarlierConversation, in session: AgentSession) async throws {
        guard !session.status.isMidTurn else { return }
        let harness = session.record.harness
        let isTaken = { [self] in sessions.contains { $0 !== session && $0.record.sessionID == conversation.id } }
        if session.reopen(conversation.id, asCopy: isTaken()) { return }
        let history = try await cliSessions.read(harness, conversation.id, session.folder)
        // A turn, or a move to the other harness, can have begun meanwhile.
        guard !session.status.isMidTurn, session.record.harness == harness else { return }
        session.begin(with: [.sessionStarted(SessionRef(id: conversation.id), model: session.record.model),
                             .notice(CLISessions.explanation)] + history,
                      from: SessionRef(id: conversation.id), asCopy: isTaken())
    }
}

extension AgentSession {
    /// Goes back to a conversation from this agent's log. False when the log doesn't have it. `asCopy`
    /// is for a session another agent is on: two can't write to one.
    fileprivate func reopen(_ id: String, asCopy: Bool) -> Bool {
        let all = log.conversations(harness: record.harness, model: record.model)
        guard let index = all.dropLast().lastIndex(where: { $0.origin?.session.id == id }), let origin = all[index].origin else { return false }
        let chosen = all[index]
        leaveConversation()
        // Again, for what leaving added.
        log.bringBack(index, of: log.conversations(harness: record.harness, model: record.model))
        if chosen.harness != record.harness { move(to: chosen.harness, model: chosen.model) }
        resume(chosen.events, from: origin.session, branch: origin.branch ?? (asCopy ? SessionBranch(from: origin.session) : nil))
        return true
    }

    fileprivate func begin(with events: [AgentEvent], from origin: SessionRef, asCopy: Bool) {
        leaveConversation()
        log.append(contentsOf: [.cleared] + events)
        resume(events, from: origin, branch: asCopy ? SessionBranch(from: origin) : nil)
    }

    private func resume(_ events: [AgentEvent], from origin: SessionRef, branch: SessionBranch?) {
        transcript = Transcript(replaying: events)
        record.sessionID = branch == nil ? origin.id : nil
        record.branch = branch
        recordChanged()
        // A conversation cleared while it waited for a limit was left waiting.
        if status != .idle { ingest(.status(.idle)) }
    }
}
