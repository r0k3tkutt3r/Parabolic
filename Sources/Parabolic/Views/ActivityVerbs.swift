import ParabolicKit

extension AgentSession {
    /// The word this agent's spinner shows for the turn in progress, in place of "Thinking", "Reading"
    /// and the rest, or nil when the user hasn't asked for them or the harness has none. It is chosen
    /// from the turn's first message, so it holds still while the turn runs, including through steering.
    func activityVerb(enabled: Bool) -> String? {
        let verbs = record.harness.activityVerbs
        guard enabled, !verbs.isEmpty else { return nil }
        var seed = ""
        for item in transcript.items.reversed() {
            if case .turnEnd(_, let summary) = item, summary.role == nil { break }
            if case .user(let id, _, _) = item { seed = id }
        }
        return verbs[Int(Self.fnv1a(seed) % UInt64(verbs.count))]
    }

    /// Unlike `hashValue`, the same on every launch and in every pane.
    private static func fnv1a(_ text: String) -> UInt64 {
        text.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
    }
}
