import Foundation

/// The one thing an agent's sidebar row, pane header, toolbar and notification all say about it.
/// `AgentStatus` is what's saved; this adds what's waiting on the user and how the last turn went.
public enum AgentDisplayState: Hashable, Sendable {
    case idle
    case working(AgentActivity, verb: String? = nil)
    /// Cards are waiting on the user; `kind` is the oldest one's.
    case needs(PendingRequest.Kind, count: Int)
    /// A turn ended that the user hasn't looked at.
    case finished
    /// The last turn failed. `cause` is its first line.
    case failed(cause: String?)
    case waitingForReset(until: Date?)
    /// The limit has reset, and the turn waits for the user's Continue.
    case readyToContinue

    static let maxCauseLength = 60

    public init(transcript: Transcript, hasUnseenResult: Bool = false, waitingUntil: Date? = nil,
                canContinue: Bool = false, verb: String? = nil) {
        // Only a waiting turn can hold requests, and finding them reads every row.
        let pending = transcript.status == .awaitingApproval ? transcript.pendingRequests : []
        if let first = pending.first {
            self = .needs(first.kind, count: pending.count)
        } else if transcript.status == .waitingForReset {
            self = canContinue ? .readyToContinue : .waitingForReset(until: waitingUntil)
        } else if let activity = transcript.activity {
            self = .working(activity, verb: verb)
        } else {
            switch transcript.lastTurnEnd {
            case .failed(let message): self = .failed(cause: AgentAlert.firstLine(of: message).map(Self.clamped))
            case .interrupted: self = .idle
            case .finished, nil:
                if transcript.status == .error { self = .failed(cause: nil) }
                else { self = hasUnseenResult ? .finished : .idle }
            }
        }
    }

    public var label: String {
        switch self {
        case .idle: "Idle"
        case .working(let activity, let verb): activity.label(verb: verb) + "…"
        case .needs(let kind, 1): kind.title
        case .needs(let kind, let count): "\(count) requests · \(kind.title)"
        case .finished: "Finished"
        case .failed(let cause): cause.map { "Failed: \($0)" } ?? "Failed"
        case .waitingForReset(let until):
            until.map { "Waiting for reset, \($0.formatted(.dateTime.weekday(.abbreviated).hour().minute()))" }
                ?? "Waiting for reset"
        case .readyToContinue: "Continue?"
        }
    }

    /// An SF Symbol, different for every state so none depends on its color. Working draws an
    /// animated ring instead where there is room to.
    public var symbol: String {
        switch self {
        case .idle: "circle"
        case .working: "circle.dotted"
        case .needs(.permission, _): "hand.raised.fill"
        case .needs(.question, _): "questionmark.bubble.fill"
        case .needs(.plan, _): "list.bullet.clipboard.fill"
        case .finished: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        case .waitingForReset: "clock.fill"
        case .readyToContinue: "play.circle.fill"
        }
    }

    public var needsInput: Bool {
        switch self {
        case .needs, .readyToContinue: true
        default: false
        }
    }

    private static func clamped(_ text: String) -> String {
        text.count <= maxCauseLength ? text : text.prefix(maxCauseLength - 1) + "…"
    }
}

extension PendingRequest.Kind {
    /// What the user is asked to do.
    public var title: String {
        switch self {
        case .permission: "Review permission"
        case .question: "Answer question"
        case .plan: "Review plan"
        }
    }
}

extension Transcript {
    enum TurnEnding: Equatable {
        case finished, interrupted
        case failed(String)
    }

    /// How the newest turn ended; nil when none has since the user's last message.
    var lastTurnEnd: TurnEnding? {
        for item in items.reversed() {
            switch item {
            case .failure(_, let message): return .failed(message)
            case .turnEnd(_, let summary): return summary.interrupted ? .interrupted : .finished
            case .user: return nil
            default: continue
            }
        }
        return nil
    }
}

extension AgentSession {
    /// `verb` stands in for "Thinking", "Reading" and the rest while it works.
    public func displayState(verb: String? = nil) -> AgentDisplayState {
        AgentDisplayState(transcript: transcript, hasUnseenResult: hasUnseenResult,
                          waitingUntil: record.wait?.until, canContinue: canContinue, verb: verb)
    }

    /// A turn ended out of sight, and nothing since has started or asked for anything.
    public var hasUnreadDot: Bool {
        guard hasUnseenResult else { return false }
        switch displayState() {
        case .finished, .failed: return true
        default: return false
        }
    }
}
