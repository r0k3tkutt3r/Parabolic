import Foundation

/// What an agent does when its harness's usage limit stops a turn.
public enum FailoverPolicy: String, Codable, Sendable, CaseIterable {
    /// The turn stays stopped.
    case off
    /// The task moves to the other harness, once.
    case once = "switch"
    /// The task moves back and forth, each time one harness runs out.
    case pingPong
}

/// An agent's task passing from one harness to another, which is told of it in `message`.
public struct Handoff: Hashable, Codable, Sendable {
    public let from: HarnessKind
    public let fromModel: String
    public let to: HarnessKind
    public let toModel: String
    public let message: String
}

/// A task waiting for a usage limit to reset.
public struct LimitWait: Hashable, Codable, Sendable {
    public let until: Date
    /// What the user typed since the limit, to go along when the task goes on.
    var unsent: [UserInput]
    /// The turn's `hops` and `senders`, which nothing else keeps over a relaunch.
    var hops: Int?
    var senders: Set<AgentID>?
    /// The limit has reset, but another agent started the turn, so it goes on only at the user's word.
    var isReady: Bool?
}

enum Failover {
    enum Step: Equatable {
        case stop
        case run(HarnessKind)
        case wait(until: Date)
    }

    /// How long to wait before trying again when nobody knows when a limit resets.
    static let retryInterval: TimeInterval = 30 * 60

    /// `blockedUntil` is when a harness's limit resets, or nil when it has room. Staying put comes
    /// first: the harness still has the conversation.
    static func step(_ policy: FailoverPolicy, on current: HarnessKind, hasMoved: Bool,
                     blockedUntil: (HarnessKind) -> Date?) -> Step {
        guard policy != .off else { return .stop }
        let others = policy == .once && hasMoved ? [] : HarnessKind.allCases.filter { $0 != current }
        var earliest = Date.distantFuture
        for kind in [current] + others {
            guard let reset = blockedUntil(kind) else { return .run(kind) }
            earliest = min(earliest, reset)
        }
        return .wait(until: earliest)
    }
}

extension PermissionMode {
    /// The mode of `harness` closest to this one that lets the agent do no more.
    func closest(in harness: HarnessKind) -> PermissionMode {
        let strictestFirst: [PermissionMode] = [.plan, .default, .acceptEdits, .auto]
        let allowed = strictestFirst.prefix(through: strictestFirst.firstIndex(of: self)!)
        return allowed.last(where: harness.permissionModes.contains) ?? .plan
    }
}

extension Handoff {
    private static let recentMessages = 10
    private static let messageLimit = 2_000
    private static let requestLimit = 8_000
    private static let fileLimit = 50

    /// What a harness that never saw the conversation needs to go on with it, from the agent's own
    /// log: the harness that has the conversation is out of usage, so it can't be asked.
    static func brief(of events: [AgentEvent], from harness: HarnessKind) -> UserInput {
        let transcript = Transcript(replaying: events)
        var messages: [(isUser: Bool, text: String, attachments: [Attachment])] = []
        // Where the unfinished turn's messages start: everything before was already answered.
        var start = 0
        // What the agent was to go on with, when it only stopped to have its conversation compacted.
        var paused: CompactionNotes?
        for item in transcript.items {
            switch item {
            case .user(_, let text, let attachments): messages.append((true, text, attachments))
            case .assistant(_, let text, _): messages.append((false, text, []))
            case .compaction(let compaction) where compaction.notes.next != nil: paused = compaction.notes
            case .turnEnd(_, let summary) where summary.role != nil && !summary.interrupted: break
            case .turnEnd:
                start = messages.endIndex
                paused = nil
            default: break
            }
        }
        let users = messages.indices.filter { messages[$0].isUser }
        var requests = users.filter { $0 >= start }
        if requests.isEmpty { requests = users.suffix(1) }
        let recent = messages.indices.suffix(recentMessages).filter { !requests.contains($0) }
        func lines(_ shown: [Int]) -> String {
            shown.map { "\(messages[$0].isUser ? "User" : "Agent"): \(clamp(messages[$0].text, to: messageLimit))" }
                .joined(separator: "\n\n")
        }

        var parts = ["""
        You're taking over a task from \(harness.displayName), which hit its usage limit partway through. You're in the \
        same folder, but you have none of that conversation: what follows is from its log. Check the state of the files \
        before changing anything, since the last step may be half done. Then carry the current request through to the end \
        without waiting to be asked. Requests from before it are already dealt with, so don't do them again.
        """]
        if !requests.isEmpty {
            parts.append("## Current request\n\n" + requests.map { clamp(messages[$0].text, to: requestLimit) }.joined(separator: "\n\n"))
        }
        if let paused, let next = paused.next {
            parts.append("## Next step\n\nPart of the request is done. The agent was about to go on with this:\n\n"
                + clamp(next, to: requestLimit))
            parts.append("## Its notes on the work so far\n\n" + clamp(paused.keep, to: requestLimit))
        }
        let progress = recent.filter { $0 >= start }
        if !progress.isEmpty { parts.append("## Done on it so far, oldest first\n\n" + lines(progress)) }
        if !transcript.todos.isEmpty {
            let lines = transcript.todos.map { todo in
                let mark = switch todo.status {
                case .pending: "[ ]"
                case .inProgress: "[~]"
                case .completed: "[x]"
                }
                return "- \(mark) \(todo.title)"
            }
            parts.append("## Todo list ([~] is in progress)\n\n" + lines.joined(separator: "\n"))
        }
        let files = changedFiles(events)
        if !files.isEmpty {
            var lines = files.suffix(fileLimit).map { "- \($0)" }
            if files.count > fileLimit { lines.insert("- \(files.count - fileLimit) earlier ones", at: 0) }
            parts.append("## Files changed\n\n" + lines.joined(separator: "\n"))
        }
        let first = users.first.flatMap { $0 < start && !requests.contains($0) ? $0 : nil }
        if let first {
            parts.append("## How the conversation began (background, already dealt with)\n\n" + clamp(messages[first].text, to: requestLimit))
        }
        let earlier = recent.filter { $0 < start && $0 != first }
        if !earlier.isEmpty { parts.append("## Messages before the current request (background)\n\n" + lines(earlier)) }
        let quoted = Set(recent + requests).union([first].compactMap(\.self)).sorted()
        let attachments = quoted.flatMap { messages[$0].attachments }
            .filter { FileManager.default.fileExists(atPath: $0.url.path) }
        return UserInput(text: parts.joined(separator: "\n\n"), attachments: attachments)
    }

    /// Each once, in the order they were last changed.
    private static func changedFiles(_ events: [AgentEvent]) -> [String] {
        var files: [String] = []
        for event in events {
            if case .cleared = event { files = [] }
            guard case .fileChange(_, let path, _) = event else { continue }
            files.removeAll { $0 == path }
            files.append(path)
        }
        return files
    }

    private static func clamp(_ text: String, to limit: Int) -> String {
        text.count <= limit ? text : text.prefix(limit) + "… (cut short)"
    }
}
