import Foundation

/// What the user is told before turning on forwarding.
public struct ForwardingConfirmation: Equatable, Sendable {
    public let title: String
    public let message: String
}

/// A start as the user sets it up.
public struct StartDraft: Equatable, Sendable {
    /// Who starts.
    public enum Target: Equatable, Sendable {
        case agent(AgentID)
        /// An agent created as the start is set.
        case new(HarnessKind, model: String, folder: URL, mode: PermissionMode)
    }

    public let source: AgentID
    public let target: Target
    public let prompt: String
    public let includesFinalMessage: Bool
    /// The start this one is an edit of.
    public let editing: Chain?

    public init(source: AgentID, target: Target, prompt: String, includesFinalMessage: Bool, editing: Chain? = nil) {
        self.source = source; self.target = target; self.prompt = prompt
        self.includesFinalMessage = includesFinalMessage; self.editing = editing
    }

    var trimmedPrompt: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
    public var isComplete: Bool { !trimmedPrompt.isEmpty }
}

/// What the user is told while setting up a start.
public struct StartNotes: Equatable, Sendable {
    /// When it runs.
    public let timing: String
    public let warnings: [String]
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
        paragraphs += warnings(from: from, to: receiver, in: to.folder, to.record.harness, to.permissionMode, passesOutput: true)
        if chain(from: source, to: target)?.repeats == false {
            paragraphs.append("This replaces the start already set for \(receiver).")
        }
        paragraphs.append("Every turn \(sender) finishes from now on is sent to \(receiver). "
                          + "To stop, choose \(receiver) again in Send Output To, or use the arrow chip.")
        if loop(through: Chain(source: source, target: target)) != nil {
            paragraphs.append("This closes a loop: they keep passing work around, and using up your limits, until you choose Stop Loop on the arrow chip.")
        }
        return ForwardingConfirmation(title: "Send \(sender)’s output to \(receiver)?",
                                      message: paragraphs.joined(separator: "\n\n"))
    }

    /// nil when one of the agents is gone.
    public func notes(on draft: StartDraft) -> StartNotes? {
        guard let from = session(draft.source) else { return nil }
        let sender = from.record.name
        let passesOutput = draft.includesFinalMessage || draft.prompt.contains("{final_text}")
        var warnings: [String] = []
        if let old = draft.editing, !chains.contains(old) {
            warnings.append("The start you were editing has already run or been replaced. Setting this one adds another.")
        }
        switch draft.target {
        case .agent(let id):
            guard let to = session(id) else { return nil }
            if let old = chain(from: draft.source, to: id), old != draft.editing {
                warnings.append(old.repeats ? "This replaces Send Output To: \(sender)’s turns stop going to \(to.record.name)."
                                : "This replaces the start already set for \(to.record.name).")
            }
            warnings += self.warnings(from: from, to: to.record.name, in: to.folder, to.record.harness, to.permissionMode,
                                      passesOutput: passesOutput)
        case .new(let harness, _, let folder, let mode):
            warnings += self.warnings(from: from, to: "the new agent", in: folder, harness, mode, passesOutput: passesOutput)
        }
        let turn = from.status.isMidTurn ? "\(sender) is working, so this runs when its current turn finishes."
            : "This runs when \(sender) next finishes a turn."
        return StartNotes(timing: "\(turn) It runs once. A turn that is stopped or fails doesn’t count.", warnings: warnings)
    }

    /// What may surprise the user about work passing from one agent to another.
    private func warnings(from: AgentSession, to receiver: String, in folder: URL, _ harness: HarnessKind, _ mode: PermissionMode,
                          passesOutput: Bool) -> [String] {
        let sender = from.record.name
        let origin = from.folder.standardizedFileURL, folder = folder.standardizedFileURL
        var warnings: [String] = []
        if origin.path != folder.path {
            let labels = ProjectLabel.labels(for: workspaces.map(\.folder) + [origin, folder])
            let (here, there) = (labels[origin] ?? "", labels[folder] ?? "")
            warnings.append(passesOutput ? "This crosses projects: what \(sender) writes in \(here) goes to an agent working in \(there)."
                            : "This crosses projects: \(sender) works in \(here), and \(receiver) in \(there).")
        }
        if mode.isLooser(than: from.permissionMode) {
            warnings.append("This reaches an agent that asks you about less: \(receiver) is in “\(harness.label(for: mode))”, "
                            + "and \(sender) in “\(from.record.harness.label(for: from.permissionMode))”.")
        }
        return warnings
    }

    /// What deleting the folder takes with it.
    public func deletionWarning(for workspace: Workspace) -> String {
        var sentences = ["This will also delete all chats in this workspace."]
        let workers = hiddenWorkers(under: agents(under: workspace)).count
        if workers == 1 { sentences.append("The chat of its finished worker in another folder is deleted too.") }
        if workers > 1 { sentences.append("The chats of its \(workers) finished workers in other folders are deleted too.") }
        sentences.append("The folder and its files will stay on disk.")
        return sentences.joined(separator: " ")
    }

    /// What removing the agent takes with it.
    public func removalWarning(for id: AgentID) -> String {
        var sentences = ["Its conversation history is deleted."]
        if session(id)?.status.isMidTurn == true { sentences.append("Its unfinished work is stopped.") }
        let workers = session(id).map { hiddenWorkers(under: [$0]).count } ?? 0
        if workers == 1 { sentences.append("The chat of its finished worker is deleted too.") }
        if workers > 1 { sentences.append("The chats of its \(workers) finished workers are deleted too.") }
        let name = { (id: AgentID) in self.session(id)?.record.name ?? "" }
        let targets = chains.filter { $0.source == id && $0.repeats }.map { name($0.target) }
        let sources = chains.filter { $0.target == id && $0.repeats }.map { name($0.source) }
        let starts = chains.filter { $0.source == id && !$0.repeats }.map { name($0.target) }
        let startedBy = chains.filter { $0.target == id && !$0.repeats }.map { name($0.source) }
        if !targets.isEmpty { sentences.append("It stops sending its output to \(targets.formatted()).") }
        if !sources.isEmpty {
            sentences.append("\(sources.formatted()) \(sources.count == 1 ? "stops" : "stop") sending output to it.")
        }
        if !starts.isEmpty { sentences.append("It no longer starts \(starts.formatted()) when it finishes.") }
        if !startedBy.isEmpty { sentences.append("It no longer starts when \(startedBy.formatted()) \(startedBy.count == 1 ? "finishes" : "finish").") }
        return sentences.joined(separator: " ")
    }
}
