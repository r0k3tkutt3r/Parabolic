/// What the decision cards say about a request, apart from how they draw it.
extension Approval {
    /// The command or path in full. `detail` usually holds it, but when it doesn't include what
    /// `summary` shows (an old log kept the agent's description there) both are needed.
    public var request: String {
        guard let detail else { return summary }
        let shown = summary.hasSuffix("…") ? String(summary.dropLast()) : summary
        // An input shown as JSON repeats nothing its detail doesn't list field by field.
        let isCovered = summary.hasPrefix("{") || detail.replacing("\n", with: " ").contains(shown)
        return isCovered ? detail : summary + "\n\n" + detail
    }

    /// What the card tells the person is waiting, scoped to this request.
    public var waitingLine: String {
        let noun = switch tool {
        case "Bash", "Shell": "command"
        case "Edit", "Write", "MultiEdit", "NotebookEdit": "change"
        default: "request"
        }
        return "This \(noun) waits for your answer."
    }

    /// Whether "allow for session" is a real choice for this request. Without a grant the harness
    /// has nothing to keep, so the button would only repeat "allow once".
    public var offersSession: Bool { grant != nil }
}

extension Question {
    /// One question of a record, with what was answered.
    public struct Answered: Hashable, Sendable {
        public let id: String
        public let header: String
        public let prompt: String
        /// nil when nothing was answered.
        public let answer: String?
    }

    /// Every question in the order asked, paired with its answer.
    public func answered(_ answers: QuestionAnswers) -> [Answered] {
        items.map { item in
            let given = answers[item.id] ?? []
            return Answered(id: item.id, header: item.header, prompt: item.prompt,
                            answer: given.isEmpty ? nil : given.joined(separator: ", "))
        }
    }
}
