import Foundation

/// The one thing an agent's sidebar row, pane header, toolbar and notification all say about it.
/// `AgentStatus` is what's saved; this adds what's waiting on the user and how the last turn went.
public enum AgentDisplayState: Hashable, Sendable {
    /// No turn has run in this conversation.
    case ready
    case working(AgentActivity, verb: String? = nil)
    /// Cards are waiting on the user; `kind` is the oldest one's.
    case needs(PendingRequest.Kind, count: Int)
    case finished(isUnseen: Bool)
    /// The user interrupted the last turn.
    case stopped
    /// The last turn failed. `cause` is the diagnosis' title, or else the message's first line.
    case failed(cause: String?, isDiagnosed: Bool = false)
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
            case .failed(let message): self = .failure(message)
            case .interrupted: self = .stopped
            case _ where transcript.status == .error: self = .failed(cause: nil)
            case .finished: self = .finished(isUnseen: hasUnseenResult)
            case nil: self = .ready
            }
        }
    }

    /// A failed turn, worded as its card in the transcript is wherever the message is recognized.
    static func failure(_ message: String) -> AgentDisplayState {
        let diagnosis = FailureDiagnosis.diagnose(message)
        return diagnosis.cause == .unknown ? .failed(cause: AgentAlert.firstLine(of: message))
            : .failed(cause: diagnosis.title, isDiagnosed: true)
    }

    public var label: String {
        guard case .failed(let cause?, false) = self, cause.count > Self.maxCauseLength else { return fullLabel }
        return "Error: \(cause.prefix(Self.maxCauseLength - 1))…"
    }

    /// The label with a long cause left whole, for where there's room to read it.
    public var fullLabel: String {
        switch self {
        case .ready: "Ready"
        case .working(let activity, let verb): activity.label(verb: verb) + "…"
        case .needs(let kind, 1): kind.status
        case .needs(let kind, let count): "\(kind.status) · \(count) requests"
        case .finished: "Finished"
        case .stopped: "Stopped"
        case .failed(let cause?, let isDiagnosed): isDiagnosed ? cause : "Error: \(cause)"
        case .failed: "Error"
        case .waitingForReset(let until):
            until.map { "Waiting for reset, \($0.formatted(.dateTime.weekday(.abbreviated).hour().minute()))" }
                ?? "Waiting for reset"
        case .readyToContinue: "Continue?"
        }
    }

    /// What the sidebar row says under the name. Once a turn is over, what was asked tells more than the state.
    public func rowText(request: String?) -> String {
        guard let asked = Self.oneLine(request) else { return label }
        return switch self {
        case .ready, .finished(isUnseen: false): asked
        case .finished, .stopped: "\(label) · \(asked)"
        default: label
        }
    }

    /// The row as VoiceOver reads it: the state is said even where only the request shows.
    public func spokenRow(name: String, request: String?, isUnread: Bool = false) -> String {
        [name, fullLabel, isUnread ? "unread" : nil, Self.oneLine(request)].compactMap(\.self).joined(separator: ", ")
    }

    private static func oneLine(_ text: String?) -> String? {
        let line = text?.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        return line?.isEmpty == false ? line : nil
    }

    /// An SF Symbol, different for every state so none depends on its color. Working draws an
    /// animated ring instead where there is room to.
    public var symbol: String {
        switch self {
        case .ready: "circle"
        case .working: "circle.dotted"
        case .needs(.permission, _): "hand.raised.fill"
        case .needs(.question, _): "questionmark.bubble.fill"
        case .needs(.plan, _): "list.bullet.clipboard.fill"
        case .finished: "checkmark.circle.fill"
        case .stopped: "stop.circle.fill"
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
}

extension PendingRequest.Kind {
    fileprivate var status: String {
        switch self {
        case .permission: "Needs permission"
        case .question: "Needs an answer"
        case .plan: "Plan needs review"
        }
    }

    /// What a notification asks the user to do.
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

    /// How the newest turn ended; nil when none has. The user's next message puts a failure behind,
    /// but not a turn that ended: a command answered in place writes one without running another.
    var lastTurnEnd: TurnEnding? {
        var writtenSince = false
        for item in items.reversed() {
            switch item {
            case .failure(_, let message): return writtenSince ? nil : .failed(message)
            // It has nothing to say of the work, which was over before.
            case .turnEnd(_, let summary) where summary.role == .compaction && !summary.interrupted: continue
            // Only something cut short comes to rest on a pause.
            case .turnEnd(_, let summary) where summary.role == .pause: return .interrupted
            case .turnEnd(_, let summary): return summary.interrupted ? .interrupted : .finished
            case .user: writtenSince = true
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

    static let maxTooltipPromptLength = 500

    /// The newest message with words in it, cut to a length a row or tooltip can hold.
    public var lastRequest: String? {
        let asked = transcript.items.reversed().lazy.compactMap { item -> String? in
            if case .user(_, let text, _) = item, !text.isEmpty { text } else { nil }
        }.first
        return asked.map {
            $0.count <= Self.maxTooltipPromptLength ? $0 : $0.prefix(Self.maxTooltipPromptLength - 1) + "…"
        }
    }

    /// The whole status, then what the agent was last asked, which tells agents apart by their work.
    public var statusTooltip: String {
        displayState().fullLabel + "\n" + (lastRequest ?? "\(record.model) · no messages yet")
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
