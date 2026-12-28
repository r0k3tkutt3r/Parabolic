import Foundation

/// What the agent wrote when it marked a stopping point.
public struct CompactionNotes: Hashable, Codable, Sendable {
    public let keep: String
    /// nil when the work is finished.
    public let next: String?
    public init(keep: String, next: String? = nil) { self.keep = keep; self.next = next }
}

/// How far a marked compaction has come.
enum PendingCompaction: Hashable, Codable, Sendable {
    /// The turn that marked it is still running.
    case marked(CompactionNotes)
    /// That turn has ended, and the compaction is running or about to. `hops` and `senders` are the
    /// ended turn's, for the turn that goes on from it. `unsent` is what the user typed since.
    case due(CompactionNotes, hops: Int, senders: Set<AgentID>, unsent: [UserInput])
}

/// One compaction as the log and the transcript know it, reported each time it changes.
public struct Compaction: Identifiable, Hashable, Codable, Sendable {
    public enum Outcome: Hashable, Codable, Sendable {
        case running, done, failed(String), stopped
        /// None was needed, or none came of it: the context had room again, or something came in between.
        case skipped
    }
    public let id: String
    public let notes: CompactionNotes
    /// The context's size going in, in tokens.
    public let before: Int
    public var after: Int?
    public var outcome: Outcome
    public init(id: String, notes: CompactionNotes, before: Int, after: Int? = nil, outcome: Outcome) {
        self.id = id; self.notes = notes; self.before = before; self.after = after; self.outcome = outcome
    }
}

/// How a compaction went, as its harness reports it.
public enum CompactionResult: Hashable, Codable, Sendable {
    case done
    case failed(String)
    case limitReached(String, resetsAt: Date?)
}

/// When a conversation is long enough to compact, what becomes of a marked stopping point, and every
/// text Parabolic writes to the agent about it.
public enum SmartCompact {
    public static let defaultLimit = 300_000
    /// A model with a small window counts as full before `limit`.
    static let fullFraction = 0.7

    /// The size, in tokens, from which this agent's conversation counts as long.
    static func threshold(_ limit: Int, windowTokens: Int?) -> Int {
        guard let windowTokens, windowTokens > 0 else { return limit }
        return min(limit, Int(fullFraction * Double(windowTokens)))
    }

    /// `limit` is nil when the user has turned this off.
    static func isFull(_ usage: ContextUsage?, limit: Int?) -> Bool {
        guard let usage, let limit else { return false }
        return usage.usedTokens >= threshold(limit, windowTokens: usage.windowTokens)
    }

    /// How the turn that marked a stopping point ended.
    enum TurnEnd { case finished, planWaiting, cutOff }

    enum Step: Equatable { case dropMark, compact, goOn }

    static func step(after end: TurnEnd, _ notes: CompactionNotes, isFull: Bool) -> Step {
        switch end {
        // Its work may be half done.
        case .cutOff: .dropMark
        // Carrying out a Codex plan takes the conversation that has it.
        case .planWaiting: .dropMark
        case .finished: isFull ? .compact : notes.next == nil ? .dropMark : .goOn
        }
    }

    // MARK: Words

    static let sender = "[Parabolic]:"

    static func reminder(usedTokens: Int) -> String {
        "\(sender) This conversation is at \(tokens(usedTokens)) tokens, so it should be compacted soon. Don't stop what you're doing: "
            + "finish the task or phase you're on. Then, before you start the next one, call \(BridgeTool.readyToCompact.rawValue) and "
            + "end your turn, even if more tasks are left. You'll be sent on with them right after. Don't reply to this message."
    }

    static func accepted(usedTokens: Int, _ notes: CompactionNotes) -> String {
        "The context is at \(tokens(usedTokens)) tokens, so Parabolic will compact this conversation when your turn ends. Don't stop "
            + "in the middle of anything: finish what you're doing, and end your turn at the next good stopping point. If your notes "
            + "change before then, call this again. "
            + (notes.next == nil ? "You gave no next step, so you won't be sent on afterwards."
                : "After compacting, you'll be sent on with the next step you gave, so leave it until then.")
    }

    static func notYet(usedTokens: Int?) -> String {
        "No need to compact yet" + (usedTokens.map { ": the context is at \(tokens($0)) tokens" } ?? "")
            + ". Your notes weren't kept. Carry on."
    }

    static let turnedOff = "The user has turned this off. Carry on."
    static let turnOver = "This turn is already over, so your notes weren't kept. Carry on."
    static let alreadyDue = "Parabolic is already compacting this conversation, with the notes you gave before. Carry on."
    static let subagentRefusal = "Only the main agent can mark a stopping point. Carry on with your task."

    /// What Claude's `/compact` is told.
    static func summaryInstructions(_ notes: String) -> String { "The summary must keep all of this:\n\n\(notes)" }

    /// What joins a Codex conversation after its compaction, which takes no instructions.
    static func historyNotes(_ notes: String) -> String { "Notes you made just before this conversation was compacted:\n\n\(notes)" }

    enum Reason {
        case compacted, limitReset
        /// The conversation is as it was.
        case unchanged
    }

    static func goOn(_ next: String, because reason: Reason) -> String {
        let news = switch reason {
        case .compacted: "The conversation was compacted. "
        case .limitReset: "The usage limit that stopped the compaction has reset. "
        case .unchanged: ""
        }
        return "\(sender) \(news)Go on with your next step: \(next)"
    }

    /// "304k"
    public static func tokens(_ count: Int) -> String {
        switch count {
        case ..<1_000: "\(count)"
        case ..<999_500: "\((count + 500) / 1_000)k"
        default: (Double(count) / 1_000_000).formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))) + "M"
        }
    }
}

extension Compaction {
    /// "Compacted, 312k → 36k tokens"
    public var title: String {
        switch outcome {
        case .running: "Compacting…"
        // For a moment the last reading can still be one from before.
        case .done: after.flatMap { $0 < before ? "Compacted, \(SmartCompact.tokens(before)) → \(SmartCompact.tokens($0)) tokens" : nil } ?? "Compacted"
        case .failed: "Couldn't compact"
        case .stopped: "Compaction stopped"
        case .skipped: "Went on without compacting"
        }
    }

    public var failure: String? { if case .failed(let reason) = outcome { reason } else { nil } }
}
