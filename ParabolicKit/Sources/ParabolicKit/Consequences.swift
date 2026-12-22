import Foundation

/// What the user is told before turning on forwarding.
public struct ForwardingConfirmation: Equatable, Sendable {
    public let title: String
    public let message: String
}

extension AgentStore {
    /// Each agent's project folder, named so that two of the same name can be told apart.
    public var projectLabels: [AgentID: String] {
        let labels = ProjectLabel.labels(for: workspaces.map(\.folder))
        return Dictionary(uniqueKeysWithValues: sessions.compactMap { session in
            workspaces.first { $0.id == session.record.workspaceID }.flatMap { labels[$0.folder] }.map { (session.id, $0) }
        })
    }

    public func forwardingConfirmation(from source: AgentID, to target: AgentID) -> ForwardingConfirmation? {
        guard let from = session(source), let to = session(target) else { return nil }
        let labels = projectLabels
        let (sender, receiver) = (from.record.name, to.record.name)
        let (here, there) = (labels[source] ?? "", labels[target] ?? "")
        var paragraphs = ["\(sender) (\(here)) → \(receiver) (\(there))"]
        if from.record.workspaceID != to.record.workspaceID {
            paragraphs.append("This crosses projects: what \(sender) writes in \(here) goes to an agent working in \(there).")
        }
        paragraphs.append("Every turn \(sender) finishes from now on is sent to \(receiver). "
                          + "To stop, choose \(receiver) again in Send Output To, or use the arrow chip.")
        if loop(through: Chain(source: source, target: target)) != nil {
            paragraphs.append("This closes a loop: they keep passing work around, and using up your limits, until you choose Stop Loop on the arrow chip.")
        }
        return ForwardingConfirmation(title: "Send \(sender)’s output to \(receiver)?",
                                      message: paragraphs.joined(separator: "\n\n"))
    }

    /// What removing the agent takes with it.
    public func removalWarning(for id: AgentID) -> String {
        var sentences = ["Its conversation history is deleted."]
        if session(id)?.status.isMidTurn == true { sentences.append("Its unfinished work is stopped.") }
        let name = { (id: AgentID) in self.session(id)?.record.name ?? "" }
        let targets = chains.filter { $0.source == id }.map { name($0.target) }
        let sources = chains.filter { $0.target == id }.map { name($0.source) }
        if !targets.isEmpty { sentences.append("It stops sending its output to \(targets.formatted()).") }
        if !sources.isEmpty {
            sentences.append("\(sources.formatted()) \(sources.count == 1 ? "stops" : "stop") sending output to it.")
        }
        return sentences.joined(separator: " ")
    }
}
